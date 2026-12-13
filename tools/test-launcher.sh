#!/bin/sh
# test-launcher.sh - development only: run image/autoexec.sh end to end in a container standing in for the unit.
#
# BusyBox (a static one from the host, $BUSYBOX) provides the shell and the applets, as on the unit. A fake official app
# (/root/pdj/EP085_Main_R, a shell loop), a fake stick (a folder, so the stick-removal watcher stays quiet until the
# test removes it), the menu built natively with -DBM_DEV_HOST (it lists x86-64 programs), and two test apps:
# `hello` (prints what the launcher gave it, then quits) and `crashy` (fails at once), and with a throwaway key in the
# unit's key path, `secret` (hello encrypted) and `my_fw` (a stand-in for the official application, encrypted, under
# another name). There is no GPU and no X here, so the menu takes its no-screen path: gl-fb fails, gl-x11 fails,
# --fallback picks the default. The stick is a real mount with a device node, pulled at the end while the stand-in
# official application runs; bind mounts are global, as on units without unshare.
#
#   tools/test-launcher.sh          needs Docker, the toolchain image (tools/build.sh builds it) and
#                                   python3-cryptography; no host changes
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
image=${TOOLCHAIN_IMAGE:-bootmenu-toolchain:1}
busybox=${BUSYBOX:-$(command -v busybox || true)}
[ -n "$busybox" ] && file -L "$busybox" | grep -q "statically linked" \
  || { echo "needs a static busybox (apt install busybox-static), or BUSYBOX=path" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/bootmenu-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/iso/apps/hello" "$work/vol/stick" "$work/bin"
cp "$here/image/autoexec.sh" "$here/image/launcher.sh" "$work/iso/"
cp "$busybox" "$work/bin/busybox"

cat > "$work/hello.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int main(int argc, char **argv) {
    char cwd[256];
    printf("HELLO argc=%d arg1=%s cwd=%s HOME=%s HELLO_GREETING=%s BOOTMENU_APP_ID=%s\n", argc, argc > 1 ? argv[1] : "-",
           getcwd(cwd, sizeof cwd), getenv("HOME"), getenv("HELLO_GREETING"), getenv("BOOTMENU_APP_ID"));
    FILE *f = fopen("/root/data/hello/written-by-hello", "w");
    printf("HELLO /root/data writable=%s\n", f ? "yes" : "no");
    if (f) fclose(f);
    fflush(stdout);
    sleep(2);
    return 0;
}
C
printf 'int main(void) { return 3; }\n' > "$work/crashy.c"

# The standby handoff (docs/apps.md): writes the receipt it was given (unless asked not to), then exits with 76.
cat > "$work/saver.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
    const char *r = getenv("BOOTMENU_STANDBY_READY");
    printf("SAVER receipt=%s\n", r && *r ? r : "-");
    fflush(stdout);
    if (!(argc > 1 && !strcmp(argv[1], "noreceipt")) && r && *r) {
        FILE *f = fopen(r, "w");
        if (!f) { printf("SAVER could not write the receipt\n"); return 1; }
        fclose(f);
    }
    return 76;
}
C

# The stand-in official application: where it runs and what /root/data holds for it.
cat > "$work/fakefw.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static void first_line(const char *path, char *out, size_t n) {
    FILE *f = fopen(path, "r");
    out[0] = 0;
    if (f) { if (!fgets(out, (int)n, f)) out[0] = 0; fclose(f); }
    out[strcspn(out, "\n")] = 0;
}
int main(int argc, char **argv) {
    char cwd[256], dat[64], skin[64], base[64], added[64];
    first_line("/root/data/Toraiz_SP16.dat", dat, sizeof dat);
    first_line("/root/gui/Resource/skin.txt", skin, sizeof skin);
    first_line("/root/gui/Resource/base.txt", base, sizeof base);
    first_line("/root/gui/Resource/added.txt", added, sizeof added);
    printf("FAKEFW argv0=%s cwd=%s dat=%s skin=%s base=%s added=%s\n", argv[0], getcwd(cwd, sizeof cwd), dat, skin,
           base, added);
    FILE *f = fopen("/root/data/written-by-fw", "w");
    if (f) fclose(f);
    fflush(stdout);
    sleep(argc > 1 ? (unsigned)atoi(argv[1]) : 2);
    return 0;
}
C
echo "throwaway-test-key-not-for-any-unit" > "$work/test.key"

cat > "$work/test.sh" <<'TEST'
set -u
# the unit's key, where its USB autoexec hook reads it (a throwaway one here)
mkdir -p /usr/local/pdj && cp /work/test.key /usr/local/pdj/aes256.key
B=/opt/bb
mkdir -p $B && for a in $(/work/bin/busybox --list); do ln -sf /work/bin/busybox $B/$a; done
export PATH=$B
fail=0
check() { if grep -q "$2" "$3"; then echo "PASS $1"; else echo "FAIL $1 (no '$2' in $3)"; fail=1; fi; }
wait_for() { i=0; while ! grep -q "$1" "$2" 2>/dev/null && [ $i -lt ${3:-30} ]; do sleep 1; i=$((i+1)); done; }
# wait_more PATTERN FILE N [S]: until PATTERN is in FILE more than N times
wait_more() { i=0; while [ "$(grep -c "$1" "$2" 2>/dev/null)" -le "$3" ] && [ $i -lt ${4:-30} ]; do sleep 1; i=$((i+1)); done; }

# the unit: a official app, its settings in /root/data, its screen resources in /root/gui
mkdir -p /root/pdj /root/data /root/gui/Resource
echo "unit settings" > /root/data/Toraiz_SP16.dat
echo "unit skin" > /root/gui/Resource/skin.txt
echo "unit base" > /root/gui/Resource/base.txt
printf '#!/bin/sh\ntrap "exit 0" TERM\nwhile :; do sleep 1; done\n' > /root/pdj/EP085_Main_R
chmod 0755 /root/pdj/EP085_Main_R
( cd /root/pdj && ./EP085_Main_R & )
sleep 1; pidof EP085_Main_R >/dev/null && echo "official app running"

# the stick: a mount whose device node goes away when it is pulled, as on the unit
S=/stick
mkdir -p $S && mknod /dev/fakestick b 7 200 && mount -t tmpfs /dev/fakestick $S
export BOOTMENU_MOUNT_MODE=global
cp /work/apps/crashy $S/crashy
cp /work/apps/saver $S/saver
cp /work/apps/secret.enc $S/secret.enc
cp /work/apps/my_fw $S/my_fw
mkdir -p $S/my_fw-gui/Resource         # only what differs: one changed file, one new one
echo "mod skin" > $S/my_fw-gui/Resource/skin.txt
echo "mod added" > $S/my_fw-gui/Resource/added.txt
mkdir -p $S/apps/scriptapp
printf 'name=Script App\nexe=run.sh\nargs=--flag\n' > $S/apps/scriptapp/app.ini
cat > $S/apps/scriptapp/run.sh <<'SCR'
#!/bin/sh
echo "SCRIPTAPP argc=$# arg1=${1:--} id=$BOOTMENU_APP_ID"
mkdir -p /root/data/scriptapp
echo "ok" > /root/data/scriptapp/written-by-script
exit 0
SCR
chmod 0755 $S/apps/scriptapp/run.sh
printf 'default=hello\ntimeout=3\nssh=0\n' > $S/bootmenu.conf
printf 'greeting=hi there\n' > $S/hello.conf

orig_fw_pid=$(pidof EP085_Main_R)
touch $S/SP16_SAFE_MODE
sh /work/iso/autoexec.sh $S
check "SP16_SAFE_MODE bypasses launcher" "safe mode flag present" $S/bootmenu.log
[ "$(pidof EP085_Main_R)" = "$orig_fw_pid" ] && [ ! -f /tmp/bootmenu/runner.pid ] \
  && echo "PASS safe mode left official app running (same pid)" \
  || { echo "FAIL safe mode modified official app or started runner"; fail=1; }
rm -f $S/SP16_SAFE_MODE $S/bootmenu.log

printf '# comment\r\ndefault=hello\r\nssh=0\r\nssh_ip=10.20.30.40\r\nssh_netmask=255.255.0.0\r\nautostart=1\r\nhttp=1\r\nhttp_port=8081\r\nwait_official=0\r\nunrelated=skip\r\n' > /tmp/rc_multi.conf
sed -n '/^read_conf()/,/^}/p' /work/iso/launcher.sh > /tmp/rc_fn.sh
rc_out=$(
  unset BOOTMENU_DEFAULT BOOTMENU_SSH BOOTMENU_SSH_IP BOOTMENU_SSH_NETMASK BOOTMENU_AUTOSTART BOOTMENU_HTTP BOOTMENU_HTTP_PORT BOOTMENU_WAIT_OFFICIAL BOOTMENU_UNRELATED
  . /tmp/rc_fn.sh
  read_conf /tmp/rc_multi.conf BOOTMENU_ 'ssh*|autostart|http|http_port|wait_official'
  printf 'SSH=%s IP=%s MASK=%s AUTO=%s HTTP=%s HPORT=%s WOFF=%s DEF=%s UNREL=%s\n' \
    "${BOOTMENU_SSH:-}" "${BOOTMENU_SSH_IP:-}" "${BOOTMENU_SSH_NETMASK:-}" \
    "${BOOTMENU_AUTOSTART:-}" "${BOOTMENU_HTTP:-}" "${BOOTMENU_HTTP_PORT:-}" \
    "${BOOTMENU_WAIT_OFFICIAL:-}" "${BOOTMENU_DEFAULT:-UNSET}" "${BOOTMENU_UNRELATED:-UNSET}"
)
rm -f /tmp/rc_multi.conf /tmp/rc_fn.sh
[ "$rc_out" = "SSH=0 IP=10.20.30.40 MASK=255.255.0.0 AUTO=1 HTTP=1 HPORT=8081 WOFF=0 DEF=UNSET UNREL=UNSET" ] \
  && echo "PASS read_conf parsed multi-key bootmenu.conf (ssh_ip, autostart, http, http_port, wait_official)" \
  || { echo "FAIL read_conf multi-key parse: got '$rc_out'"; fail=1; }

printf 'default=hello\ntimeout=3\nssh=0\nssh_ip=169.254.16.99\n' > $S/bootmenu.conf
sh /work/iso/autoexec.sh $S
L=$S/bootmenu.log
wait_for "runner: hello exited" $L 30
wait_for "starting official" $L 15
sleep 1
check "the stub logged the hook" "autoexec.sh stub: hook ran" $L
check "menu fell back to the default without a screen" "menu: no screen; the default entry was chosen" $L
check "official app stopped before the app" "runner: launching hello" $L
check "embedded app unpacked" "embedded app hello unpacked to RAM" $L
grep -qF " /tmp/bootmenu/run tmpfs " /proc/mounts \
  && echo "PASS /tmp/bootmenu/run is mounted as tmpfs" || { echo "FAIL /tmp/bootmenu/run not tmpfs"; fail=1; }
[ -L /tmp/bootmenu/apps/hello ] && [ -d /tmp/bootmenu/run/embedded/hello ] \
  && echo "PASS embedded app staged in /tmp/bootmenu/run/embedded" \
  || { echo "FAIL embedded app not staged in /tmp/bootmenu/run/embedded"; fail=1; }
check "app got its conf as HELLO_*" "HELLO_GREETING=hi there" $L
check "app args from app.ini" "arg1=--demo" $L
check "/root/data redirected to the stick" "/root/data writable=yes" $L
[ -f $S/hello-data/hello/written-by-hello ] && echo "PASS data landed on the stick" || { echo "FAIL data not on the stick"; fail=1; }
[ -f /root/data/hello/written-by-hello ] && { echo "FAIL data landed on the unit's /root/data"; fail=1; } || echo "PASS nothing written to the unit's /root/data"
check "after a headless run the official app comes back" "runner: starting official" $L
pidof EP085_Main_R >/dev/null && echo "PASS official app running again" || { echo "FAIL official app not running"; fail=1; }
[ ! -f $S/bootmenu.last ] && echo "PASS a no-screen default does not change the remembered choice" \
  || { echo "FAIL bootmenu.last written without a user choice"; fail=1; }

CTL=/tmp/bootmenu/ctl.sh
sh $CTL list > /tmp/list.txt 2>&1; cat /tmp/list.txt
check "ctl list shows the stick app" "crashy@stick" /tmp/list.txt
check "ctl list shows scriptapp" "scriptapp@stick" /tmp/list.txt
[ ! -f /tmp/bootmenu/httpd.pid ] && echo "PASS http=0 default does not start httpd" || { echo "FAIL httpd.pid exists when http=0"; fail=1; }
sh $CTL run scriptapp
wait_for "runner: scriptapp exited" $L 20
wait_for "runner: menu exited" $L 10
check "scriptapp ran via /bin/sh with args and BOOTMENU_APP_ID" "SCRIPTAPP argc=1 arg1=--flag id=scriptapp" $L
check "scriptapp exited rc=0" "runner: scriptapp exited rc=0" $L
[ -f $S/scriptapp-data/scriptapp/written-by-script ] && echo "PASS scriptapp wrote data to stick" || { echo "FAIL no scriptapp data on stick"; fail=1; }
[ -f /root/data/scriptapp/written-by-script ] && { echo "FAIL scriptapp wrote to unit /root/data"; fail=1; } || echo "PASS scriptapp did not write to unit /root/data"
sh $CTL run crashy
wait_for "runner: crashy exited" $L 20
check "a failing app is reported" "crashy stopped right away (exit code 3" $L
wait_for "runner: menu exited" $L 10
sh $CTL status
cp /work/apps/hello /tmp/hello.new
sh $CTL update hello2 < /tmp/hello.new
wait_for "runner: hello2 exited" $L 20
[ -f $S/hello2 ] && echo "PASS ctl update wrote the app beside autoexec.bin" || { echo "FAIL no $S/hello2"; fail=1; }
check "updated app ran from RAM" "hello2: copied to RAM" $L
[ -x /tmp/bootmenu/run/hello2.bin ] && echo "PASS updated app cached in /tmp/bootmenu/run" || { echo "FAIL /tmp/bootmenu/run/hello2.bin missing"; fail=1; }
if ls /tmp/bootmenu/run/update.* >/dev/null 2>&1; then echo "FAIL leftover update.* in /tmp/bootmenu/run"; fail=1
else echo "PASS ctl update staged cleanly in /tmp/bootmenu/run"; fi
if ls $S/*.new.* >/dev/null 2>&1; then echo "FAIL H4 leftover *.new.* on stick after happy-path ctl update"; fail=1
else echo "PASS H4 ctl update happy path left zero *.new.* files on stick"; fi

echo "--- H4: ctl update atomic + read-back checksum failure injection"
h4_sha256() {
  if [ -x "$B/sha256sum" ]; then
    "$B/sha256sum" "$1" | awk '{print $1}'
  else
    /usr/bin/python3 - "$1" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PY
  fi
}
orig_h4_sha=$(h4_sha256 "$S/hello2")
new_h4_sha=$(h4_sha256 /work/apps/crashy)
rm -rf /tmp/badsum-bin /tmp/update_bad.out
mkdir -p /tmp/badsum-bin
for _sum in sha256sum md5sum cksum; do
  [ -x "$B/$_sum" ] || continue
  cat > "/tmp/badsum-bin/$_sum" <<SUMW
#!/bin/sh
case "\$1" in
  *.new.*) echo "0000000000000000000000000000000000000000000000000000000000000000  \$1"; exit 0 ;;
esac
exec $B/$_sum "\$@"
SUMW
  chmod 0755 "/tmp/badsum-bin/$_sum"
done
rc_h4=0
PATH="/tmp/badsum-bin:$PATH" "$CTL" update hello2 < /work/apps/crashy > /tmp/update_bad.out 2>&1 || rc_h4=$?
[ "$rc_h4" -ne 0 ] && echo "PASS H4 ctl update exited non-zero on checksum mismatch (rc=$rc_h4)" \
  || { echo "FAIL H4 ctl update succeeded despite checksum mismatch"; cat /tmp/update_bad.out; fail=1; }
check "H4 ctl update reported verify failed" "verify failed" /tmp/update_bad.out
if ls $S/*.new.* >/dev/null 2>&1; then echo "FAIL H4 leftover *.new.* on stick after failed ctl update"; fail=1
else echo "PASS H4 zero *.new.* files on stick after failed ctl update"; fi
if ls /tmp/bootmenu/run/update.* >/dev/null 2>&1; then echo "FAIL H4 leftover update.* in RAM after failed ctl update"; fail=1
else echo "PASS H4 zero update.* files in RAM after failed ctl update"; fi
after_h4_sha=$(h4_sha256 "$S/hello2")
if [ -n "$orig_h4_sha" ] && [ "$orig_h4_sha" = "$after_h4_sha" ] && [ "$orig_h4_sha" != "$new_h4_sha" ]; then
  echo "PASS H4 original stick binary preserved byte-for-byte (sha256=$orig_h4_sha)"
else
  echo "FAIL H4 stick binary SHA-256 changed (before=$orig_h4_sha after=$after_h4_sha new=$new_h4_sha)"; fail=1
fi
rm -rf /tmp/badsum-bin /tmp/update_bad.out /tmp/hello.new

echo "--- an encrypted app"
sh $CTL run secret
wait_for "runner: secret exited" $L 20
check "stick apps get a RAM disk" "RAM disk for apps: /tmp/bootmenu/run" $L
check "it is decrypted into RAM" "secret: decrypted to /tmp/bootmenu/run/secret.bin" $L
check "and runs" "HELLO argc=1 .*BOOTMENU_APP_ID=secret" $L
echo "--- the official application, encrypted, under another name"
sh $CTL run my_fw
wait_for "runner: my_fw exited" $L 20
check "it runs in /root/pdj from RAM" "FAKEFW argv0=/tmp/bootmenu/run/my_fw.bin cwd=/root/pdj" $L
check "it starts with a copy of the unit's settings" "FAKEFW .* dat=unit settings" $L
check "its -gui folder is laid over the unit's screen resources" "FAKEFW .* skin=mod skin base=unit base added=mod added" $L
check "...in RAM" "my_fw: screen resources: the unit's with 2 file(s) of $S/my_fw-gui over them, in RAM" $L
[ "$(cat /root/gui/Resource/skin.txt)" = "unit skin" ] && [ ! -e /root/gui/Resource/added.txt ] \
  && echo "PASS the unit's /root/gui is untouched" || { echo "FAIL the unit's /root/gui changed"; fail=1; }
[ -f $S/my_fw-data/written-by-fw ] && echo "PASS its settings stay on the stick" || { echo "FAIL no $S/my_fw-data/written-by-fw"; fail=1; }
[ -f /root/data/written-by-fw ] && { echo "FAIL it wrote to the unit's /root/data"; fail=1; } || echo "PASS nothing written to the unit's /root/data"

grep -q " /root/data \| /root/gui " /proc/mounts && { echo "FAIL a bind mount was left after the app"; fail=1; } \
  || echo "PASS the bind mounts are undone after each app"

echo "--- the standby handoff, refused"
echo "args=noreceipt" > $S/saver.ini
sh $CTL run saver
wait_for "runner: saver exited" $L 20
wait_for "runner: menu exited" $L 10
check "an app with its data on the stick is offered a receipt" "SAVER receipt=/tmp/bootmenu/power\.[^/]*/ready" $L
check "status 76 without the receipt is no standby" "saver exited with status 76 but wrote no receipt" $L
rm -f $S/saver.ini
sleep 60 < $S/bootmenu.conf &                # something keeps the stick busy
BUSY=$!
n=$(grep -c "runner: saver exited" $L)
sh $CTL run saver
wait_more "runner: saver exited" $L "$n" 20
wait_for "runner: menu (message: Could not unmount" $L 10
kill $BUSY 2>/dev/null; wait $BUSY 2>/dev/null
check "a busy stick refuses the standby" "standby refused: Could not unmount the boot stick. The power stays on." $L
check "...and the menu says why" "runner: menu (message: Could not unmount the boot stick. The power stays on.)" $L
grep -q " $S " /proc/mounts && echo "PASS the stick stays mounted" || { echo "FAIL the stick is gone"; fail=1; }
grep -q " /root/data " /proc/mounts && { echo "FAIL /root/data is still bound"; fail=1; } \
  || echo "PASS the app's storage was released"
[ -f /tmp/bootmenu/standby-in-progress ] && { echo "FAIL the standby marker stays"; fail=1; } \
  || echo "PASS the standby marker is gone"
wait_for "runner: menu exited" $L 10

echo "--- the stick is pulled while the official application runs"
echo "args=60" > $S/my_fw.ini
n=$(grep -c "FAKEFW" $L)
sh $CTL run my_fw
i=0; while [ "$(grep -c FAKEFW $L)" -le "$n" ] && [ $i -lt 20 ]; do sleep 1; i=$((i+1)); done
grep -q " /root/gui " /proc/mounts && grep -q " /root/data " /proc/mounts \
  && echo "PASS its resources and settings are bound (globally) while it runs" || { echo "FAIL not bound"; fail=1; }
cp $L /work/vol/before-pull.log
umount -l $S; rm -f /dev/fakestick
E=/tmp/bootmenu/end.log
wait_for "session over" $E 20
check "the watcher sees the stick go" "watcher: .* stick removed (/dev/fakestick)" $E
check "the application is stopped" "watcher: pid [0-9]* ended" $E
pidof my_fw.bin >/dev/null && { echo "FAIL the application still runs"; fail=1; } || echo "PASS the application is gone"
n=$(pidof EP085_Main_R | wc -w)
[ "$n" = 1 ] && echo "PASS the official software runs again, once" || { echo "FAIL official instances: $n"; fail=1; }
grep -q " /root/data \| /root/gui " /proc/mounts && { echo "FAIL a bind mount survived the pull"; grep root /proc/mounts; fail=1; } \
  || echo "PASS the bind mounts are undone"
[ "$(cat /root/data/Toraiz_SP16.dat)" = "unit settings" ] && [ "$(cat /root/gui/Resource/skin.txt)" = "unit skin" ] \
  && echo "PASS the unit's own /root/data and /root/gui are back" || { echo "FAIL the unit's files are not back"; fail=1; }
check "the session ends" "runner: session over" $E
# the session is released (runner.pid) only after its last lines: a stick put back before then finds it still active
i=0; while [ -f /tmp/bootmenu/runner.pid ] && [ $i -lt 10 ]; do sleep 1; i=$((i+1)); done
[ ! -f /tmp/bootmenu/runner.pid ] && echo "PASS the session is released after its last lines" \
  || { echo "FAIL the session still holds runner.pid"; fail=1; }

echo "--- the stick goes back in"
mknod /dev/fakestick b 7 201 && mount -t tmpfs /dev/fakestick $S
printf 'ssh=0\n' > $S/bootmenu.conf
cp /work/apps/saver $S/saver
sh /work/iso/autoexec.sh $S
wait_for "runner: menu exited" $S/bootmenu.log 20
check "the new log shows how the last session ended" "the end of the previous session, after its stick was removed" $S/bootmenu.log
check "...with its lines" "watcher: pid [0-9]* ended" $S/bootmenu.log
echo "--- log (before the pull)"; cat /work/vol/before-pull.log
echo "--- end of that session"; cat $E 2>/dev/null; sed -n '/the end of the previous session/,/^---$/p' $S/bootmenu.log

echo "--- the standby handoff, the stick released"
R=/tmp/bootmenu/run.log
sh $CTL run saver
wait_for "the panel's standby returned" $R 30
check "the receipt and status 76 start the standby" "runner: standby: the app saved and exited; releasing $S" $R
head -c "$(cat /tmp/bootmenu/run.log.off 2>/dev/null || echo 0)" $R | grep -q "releasing $S" \
  && echo "PASS the log reached the stick before it was unmounted" || { echo "FAIL the log was not copied before the unmount"; fail=1; }
check "the panel is asked only once the stick is unmounted" "standby: the stick is unmounted; asking the panel for standby" $R
check "...with the bootmenu --standby command" "panel: cannot open /dev/subucom_spi0.1" $R
check "the power staying on is logged" "the panel's standby returned with the unit still on" $R
grep -q " $S " /proc/mounts && { echo "FAIL the stick is still mounted"; fail=1; } || echo "PASS the stick is unmounted"
grep -q " /root/data " /proc/mounts && { echo "FAIL /root/data is still bound"; fail=1; } || echo "PASS the app's storage was released"
grep -q "watcher: .* stick removed" /tmp/bootmenu/end.log 2>/dev/null && { echo "FAIL the watcher took the unmount for a pull"; fail=1; } \
  || echo "PASS the watcher leaves the standby alone"
echo "--- the standby's RAM log"; sed -n '/run saver/,$p' $R | tail -25

stop_runner_clean() {
  touch /tmp/bootmenu/runner.done 2>/dev/null || true
  for pf in /tmp/bootmenu/child.pid /tmp/bootmenu/httpd.pid /tmp/bootmenu/dropbear.pid /tmp/bootmenu/runner.pid; do
    p=$(cat "$pf" 2>/dev/null || true)
    [ -n "$p" ] && kill -TERM "$p" 2>/dev/null || true
  done
  i=0
  while [ $i -lt 5 ]; do
    alive=0
    for pf in /tmp/bootmenu/runner.pid /tmp/bootmenu/httpd.pid /tmp/bootmenu/dropbear.pid; do
      p=$(cat "$pf" 2>/dev/null || true)
      [ -n "$p" ] && kill -0 "$p" 2>/dev/null && alive=1
    done
    [ "$alive" = 0 ] && break
    sleep 1; i=$((i+1))
  done
  for pf in /tmp/bootmenu/child.pid /tmp/bootmenu/httpd.pid /tmp/bootmenu/dropbear.pid /tmp/bootmenu/runner.pid; do
    p=$(cat "$pf" 2>/dev/null || true)
    [ -n "$p" ] && kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null || true
  done
  i=0
  while [ $i -lt 5 ]; do
    alive=0
    for pf in /tmp/bootmenu/runner.pid /tmp/bootmenu/httpd.pid; do
      p=$(cat "$pf" 2>/dev/null || true)
      [ -n "$p" ] && kill -0 "$p" 2>/dev/null && alive=1
    done
    [ "$alive" = 0 ] && break
    sleep 1; i=$((i+1))
  done
  umount -l /tmp/bootmenu/run 2>/dev/null || true
  rm -rf /tmp/bootmenu
}
remount_stick() {
  grep -q " $S " /proc/mounts || mount -t tmpfs /dev/fakestick $S
}

echo "--- gl-x11 + cpu crash fallback (rc=139 without choice.sh)"
stop_runner_clean
remount_stick
pidof EP085_Main_R >/dev/null || ( cd /root/pdj && ./EP085_Main_R </dev/null >/dev/null 2>&1 & )
mkdir -p /tmp/iso_crash && cp -R /work/iso/. /tmp/iso_crash/
mv /tmp/iso_crash/bootmenu /tmp/iso_crash/bootmenu.real
cat > /tmp/iso_crash/bootmenu <<'CRASHW'
#!/bin/sh
case " $* " in
  *" --render x11 "*)
    echo "WRAPPER_X11_CRASH" >> /tmp/wrapper.log
    exit 139
    ;;
  *" --render cpu --fallback "*|*" --render cpu "*" --fallback "*)
    echo "WRAPPER_CPU_CRASH" >> /tmp/wrapper.log
    exit 139
    ;;
  *" --resolve "*)
    echo "WRAPPER_RESOLVE $*" >> /tmp/wrapper.log
    ;;
esac
exec /tmp/iso_crash/bootmenu.real "$@"
CRASHW
chmod 0755 /tmp/iso_crash/bootmenu
cp /work/apps/crashy $S/crashy
printf 'default=hello\nssh=0\n' > $S/bootmenu.conf
rm -f $S/bootmenu.log /tmp/wrapper.log
sh /tmp/iso_crash/autoexec.sh $S
L=$S/bootmenu.log
wait_for "runner: hello exited" $L 20
wait_for "starting official" $L 15
sleep 1
check "gl-x11 rc=139 fell through to cpu" "gl-x11 failed (rc=139); trying cpu" $L
check "cpu rc=139 triggered headless default resolve" "cpu crashed (rc=139); no screen, the default entry was chosen without it" $L
check "wrapper simulated x11 crash" "WRAPPER_X11_CRASH" /tmp/wrapper.log
check "wrapper simulated cpu crash" "WRAPPER_CPU_CRASH" /tmp/wrapper.log
check "wrapper recorded --resolve default" "WRAPPER_RESOLVE .*--resolve default" /tmp/wrapper.log
check "FALLBACK=1 restored official app after app exit" "runner: starting official EP085_Main_R" $L
pidof EP085_Main_R >/dev/null && echo "PASS official app running after crash fallback" || { echo "FAIL official app not running after fallback"; fail=1; }

prev_off=$(grep -c "starting official" $L)
sh $CTL run crashy
wait_for "the official entry was chosen without it" $L 20
i=0; while [ "$(grep -c "starting official" $L)" -le "$prev_off" ] && [ $i -lt 15 ]; do sleep 1; i=$((i+1)); done
sleep 1
check "non-empty MSG resolves official on cpu crash" "cpu crashed (rc=139); no screen, the official entry was chosen without it" $L
check "wrapper recorded --resolve official" "WRAPPER_RESOLVE .*--resolve official" /tmp/wrapper.log
pidof EP085_Main_R >/dev/null && echo "PASS official app running after MSG fallback" || { echo "FAIL official app not running after MSG fallback"; fail=1; }

echo "--- bootmenu.log rotation (prev.log) and autostart=1"
echo "PRIOR_ROTATE_MARKER" >> $S/bootmenu.log
stop_runner_clean
pidof EP085_Main_R >/dev/null || ( cd /root/pdj && ./EP085_Main_R </dev/null >/dev/null 2>&1 & )
printf 'default=hello\nautostart=1\nssh=0\n' > $S/bootmenu.conf
rm -f $S/bootmenu.prev.log
sh /work/iso/autoexec.sh $S
L=$S/bootmenu.log
wait_for "runner: hello exited" $L 20
wait_for "runner: menu exited" $L 15
[ -f $S/bootmenu.prev.log ] && echo "PASS prior bootmenu.log rotated to bootmenu.prev.log" || { echo "FAIL bootmenu.prev.log missing"; fail=1; }
check "bootmenu.prev.log preserves prior session marker" "PRIOR_ROTATE_MARKER" $S/bootmenu.prev.log
if grep -q "PRIOR_ROTATE_MARKER" $L; then
  echo "FAIL rotated bootmenu.log still contains prior marker"; fail=1
else
  echo "PASS rotated bootmenu.log started fresh"
fi
sh /work/iso/autoexec.sh $S
check "active runner blocks duplicate launch" "a runner is already active" $L
check "active runner preserves bootmenu.prev.log" "PRIOR_ROTATE_MARKER" $S/bootmenu.prev.log
check "autostart=1 logged direct launch" "runner: autostart=1; launching default entry directly" $L
check "autostart=1 launched hello" "runner: launching hello:" $L
l_app=$(grep -n "runner: launching hello:" $L | head -n 1 | cut -d: -f1)
l_menu=$(grep -n "^runner: menu" $L | head -n 1 | cut -d: -f1)
l_exit=$(grep -n "runner: hello exited" $L | head -n 1 | cut -d: -f1)
if [ -n "$l_app" ] && [ -n "$l_menu" ] && [ -n "$l_exit" ] && [ "$l_app" -lt "$l_menu" ] && [ "$l_exit" -lt "$l_menu" ]; then
  echo "PASS autostart=1 skipped menu before launch and transitioned to menu after exit"
else
  echo "FAIL autostart=1 sequence (app=$l_app exit=$l_exit menu=$l_menu)"; fail=1
fi
stop_runner_clean
printf '=== autoexec.sh stub: hook ran only\n' > $S/bootmenu.log
printf 'default=hello\ntimeout=3\nssh=0\n' > $S/bootmenu.conf
rm -f $S/bootmenu.prev.log
sh /work/iso/autoexec.sh $S
wait_for "runner: hello exited" $S/bootmenu.log 20
[ ! -f $S/bootmenu.prev.log ] && echo "PASS 1-line stub-only log is not rotated to prev.log" \
  || { echo "FAIL stub-only log created bootmenu.prev.log"; fail=1; }

echo "--- wait_official=0 in bootmenu.conf"
stop_runner_clean
killall -TERM EP085_Main_R 2>/dev/null || true
sleep 1
killall -KILL EP085_Main_R 2>/dev/null || true
sh -c 'sleep 30' rc.local &
rc_local_pid=$!
printf 'default=hello\ntimeout=3\nssh=0\nwait_official=0\n' > $S/bootmenu.conf
rm -f $S/bootmenu.log
sh /work/iso/autoexec.sh $S
L=$S/bootmenu.log
wait_for "runner: hello exited" $L 20
kill "$rc_local_pid" 2>/dev/null || true; wait "$rc_local_pid" 2>/dev/null || true
check "wait_official=0 skipped waiting for official app" "runner: wait_official=0; skipping wait for official application" $L
check "wait_official=0 launched default app without blocking" "runner: launching hello:" $L

echo "--- poweroff standby path (rc=9)"
stop_runner_clean
killall -TERM EP085_Main_R 2>/dev/null || true
sleep 1
killall -KILL EP085_Main_R 2>/dev/null || true
mkdir -p /tmp/iso_pwr && cp -R /work/iso/. /tmp/iso_pwr/
cat > /tmp/iso_pwr/bootmenu <<'PWRSTUB'
#!/bin/sh
case " $* " in
  *" --wake-backlight "*|*" --list "*|*" --resolve "*) exit 0 ;;
esac
exit 9
PWRSTUB
chmod 0755 /tmp/iso_pwr/bootmenu
rm -f $B/poweroff $B/halt
printf '#!/bin/sh\necho "$0" > /tmp/poweroff.called\n' > $B/poweroff
cp $B/poweroff $B/halt
chmod 0755 $B/poweroff $B/halt
sleep 60 &
fake_db_pid=$!
mkdir -p /tmp/bootmenu
echo "$fake_db_pid" > /tmp/bootmenu/dropbear.pid
printf 'ssh=0\n' > $S/bootmenu.conf
rm -f $S/bootmenu.log /tmp/poweroff.called
sh /tmp/iso_pwr/autoexec.sh $S
L=/tmp/bootmenu/run.log
wait_for "runner: session over" $L 20
i=0; while [ ! -f /tmp/poweroff.called ] && [ $i -lt 10 ]; do sleep 1; i=$((i+1)); done
check "rc=9 sets standby requested" "runner: menu: power button requested standby" $L
check "rc=9 logs standby halt without official restart" "standby requested; halting without restarting official software" $L
check "rc=9 logged session over in RAM" "runner: session over" $L
pidof EP085_Main_R >/dev/null && { echo "FAIL rc=9 restarted official software"; fail=1; } || echo "PASS rc=9 did not restart official software"
! kill -0 "$fake_db_pid" 2>/dev/null && [ ! -f /tmp/bootmenu/dropbear.pid ] \
  && echo "PASS rc=9 stopped dropbear.pid" || { echo "FAIL rc=9 left dropbear.pid running"; fail=1; }
grep -q " $S " /proc/mounts && { echo "FAIL rc=9 left stick mounted"; fail=1; } || echo "PASS rc=9 unmounted stick before standby"
[ -f /tmp/poweroff.called ] && echo "PASS rc=9 invoked poweroff/halt" || { echo "FAIL rc=9 did not invoke poweroff/halt"; fail=1; }
rm -rf /tmp/iso_crash /tmp/iso_pwr /tmp/wrapper.log /tmp/poweroff.called $B/poweroff $B/halt
ln -sf /work/bin/busybox $B/poweroff
ln -sf /work/bin/busybox $B/halt

echo "--- http=1 status bridge and CGI endpoints"
stop_runner_clean
remount_stick
( cd /root/pdj && ./EP085_Main_R </dev/null >/dev/null 2>&1 & )
sleep 1
has_real_httpd=0
if command -v httpd >/dev/null 2>&1 || { command -v busybox >/dev/null 2>&1 && busybox httpd --help >/dev/null 2>&1; }; then
  has_real_httpd=1
else
  printf '#!/bin/sh\nexec sleep 60\n' > $B/httpd && chmod 0755 $B/httpd
fi
printf 'ssh=0\nhttp=1\nhttp_port=18080\n' > $S/bootmenu.conf
rm -f $S/bootmenu.log
sh /work/iso/autoexec.sh $S
L=$S/bootmenu.log
i=0; while { [ ! -f /tmp/bootmenu/run/www/index.html ] || [ ! -f /tmp/bootmenu/httpd.pid ]; } && [ $i -lt 15 ]; do sleep 1; i=$((i+1)); done
[ -f /tmp/bootmenu/run/www/index.html ] && echo "PASS start_http created index.html" || { echo "FAIL no /tmp/bootmenu/run/www/index.html"; fail=1; }
check "index.html contains canvas" "<canvas" /tmp/bootmenu/run/www/index.html
if grep -q "169\.254\.16\.16" /tmp/bootmenu/run/www/index.html; then
  echo "FAIL index.html hardcoded 169.254.16.16"; fail=1
else
  echo "PASS index.html does not hardcode 169.254.16.16"
fi

sh /tmp/bootmenu/run/www/cgi-bin/status.cgi > /tmp/cgi_status.out
check "status.cgi sets Cache-Control: no-store" "^Cache-Control: no-store" /tmp/cgi_status.out
check "status.cgi sets X-Content-Type-Options: nosniff" "^X-Content-Type-Options: nosniff" /tmp/cgi_status.out
/usr/bin/python3 - <<'PY' || fail=1
import json
raw = open("/tmp/cgi_status.out", "rb").read()
hdr, body = raw.split(b"\r\n\r\n", 1)
data = json.loads(body.decode("utf-8"))
req = {"state", "runner_pid", "child_pid", "official_pid", "uptime_s", "mem_free_kb", "carrier", "ip"}
missing = req - set(data.keys())
assert not missing, f"missing keys: {missing}"
print("PASS status.cgi valid JSON keys:", sorted(data.keys()))
PY

orig_log_path=$(cat /tmp/bootmenu/log.path)
/usr/bin/python3 - <<'PY'
open("/tmp/big.log", "w").write("".join(f"line {i}\n" for i in range(1, 601)))
PY
echo "/tmp/big.log" > /tmp/bootmenu/log.path
QUERY_STRING="lines=5" sh /tmp/bootmenu/run/www/cgi-bin/log.cgi > /tmp/cgi_log5.out
QUERY_STRING="lines=99999" sh /tmp/bootmenu/run/www/cgi-bin/log.cgi > /tmp/cgi_logmax.out
QUERY_STRING="lines=1;id" sh /tmp/bootmenu/run/www/cgi-bin/log.cgi > /tmp/cgi_loginj.out
echo "$orig_log_path" > /tmp/bootmenu/log.path
/usr/bin/python3 - <<'PY' || fail=1
def body_lines(p):
    _, b = open(p, "rb").read().split(b"\r\n\r\n", 1)
    return b.decode("utf-8").splitlines()
l5 = body_lines("/tmp/cgi_log5.out")
lmax = body_lines("/tmp/cgi_logmax.out")
linj = body_lines("/tmp/cgi_loginj.out")
assert len(l5) == 5, f"lines=5 gave {len(l5)}"
assert len(lmax) == 500, f"lines=99999 gave {len(lmax)}"
assert len(linj) == 100 and not any("uid=" in x for x in linj), f"lines=1;id gave {len(linj)}"
print("PASS log.cgi lines=5, lines=99999->500 clamp, lines=1;id->100 safe fallback")
PY

BOOTMENU_FB0=/tmp/missing-fb0 sh /tmp/bootmenu/run/www/cgi-bin/fb0.cgi > /tmp/cgi_fb_miss.out
check "fb0.cgi returns 404 when missing" "^Status: 404 Not Found" /tmp/cgi_fb_miss.out
dd if=/dev/zero of=/tmp/fake_fb0 bs=1024 count=750 2>/dev/null
BOOTMENU_FB0=/tmp/fake_fb0 sh /tmp/bootmenu/run/www/cgi-bin/fb0.cgi > /tmp/cgi_fb_ok.out
check "fb0.cgi sets Content-Length: 768000" "^Content-Length: 768000" /tmp/cgi_fb_ok.out
/usr/bin/python3 - <<'PY' || fail=1
_, b = open("/tmp/cgi_fb_ok.out", "rb").read().split(b"\r\n\r\n", 1)
assert len(b) == 768000, f"expected 768000 bytes, got {len(b)}"
print("PASS fb0.cgi streamed exact 768000 bytes")
PY

if [ "$has_real_httpd" = 1 ]; then
  /usr/bin/python3 - <<'PY' || fail=1
import json, urllib.request, urllib.error
base = "http://127.0.0.1:18080"
with urllib.request.urlopen(base + "/", timeout=5) as r:
    assert r.status == 200 and b"<canvas" in r.read()
with urllib.request.urlopen(base + "/cgi-bin/status.cgi", timeout=5) as r:
    assert r.status == 200
    assert r.headers.get("Cache-Control") == "no-store"
    assert r.headers.get("X-Content-Type-Options") == "nosniff"
    data = json.loads(r.read().decode("utf-8"))
    assert "state" in data and "runner_pid" in data
with urllib.request.urlopen(base + "/cgi-bin/log.cgi?lines=5", timeout=5) as r:
    assert r.status == 200 and len(r.read().decode("utf-8").splitlines()) == 5
try:
    urllib.request.urlopen(base + "/cgi-bin/fb0.cgi", timeout=5)
except urllib.error.HTTPError as e:
    assert e.code == 404
print("PASS live busybox httpd requests on 127.0.0.1:18080")
PY
fi

httpd_pid=$(cat /tmp/bootmenu/httpd.pid 2>/dev/null || true)
umount -l $S; rm -f /dev/fakestick
wait_for "runner: session over" /tmp/bootmenu/end.log 20
[ -n "$httpd_pid" ] && ! kill -0 "$httpd_pid" 2>/dev/null && [ ! -f /tmp/bootmenu/httpd.pid ] \
  && echo "PASS stop_http terminated httpd.pid" || { echo "FAIL httpd.pid still alive or present"; fail=1; }
rm -f /tmp/big.log /tmp/fake_fb0 /tmp/cgi_*.out

echo "--- regression: stop_http runs before umount on standby (rc=76 and rc=9)"
stop_runner_clean
mknod /dev/fakestick b 7 202 && mount -t tmpfs /dev/fakestick $S
rm -f $B/umount
cat > $B/umount <<'UMW'
#!/bin/sh
for _a in "$@"; do
  if [ "$_a" = "/stick" ]; then
    hp_file=0; [ -f /tmp/bootmenu/httpd.pid ] && hp_file=1
    hp_live=0
    if [ -f /tmp/http_watch.pid ]; then
      wp=$(cat /tmp/http_watch.pid 2>/dev/null || true)
      [ -n "$wp" ] && kill -0 "$wp" 2>/dev/null && hp_live=1
    fi
    echo "UMOUNT_STICK target=$_a httpd_pid_file=$hp_file httpd_alive=$hp_live" >> /tmp/umount_order.log
  fi
done
exec /work/bin/busybox umount "$@"
UMW
chmod 0755 $B/umount

# (a1) rc=76 standby with http=1 on default port 8080
cp /work/apps/saver $S/saver
printf 'ssh=0\nhttp=1\n' > $S/bootmenu.conf
rm -f $S/bootmenu.log /tmp/umount_order.log /tmp/http_watch.pid
pidof EP085_Main_R >/dev/null || ( cd /root/pdj && ./EP085_Main_R </dev/null >/dev/null 2>&1 & )
sh /work/iso/autoexec.sh $S
i=0; while [ ! -s /tmp/bootmenu/httpd.pid ] && [ $i -lt 15 ]; do sleep 1; i=$((i+1)); done
wait_for "runner: menu exited" /tmp/bootmenu/run.log 20
[ -s /tmp/bootmenu/httpd.pid ] && cp /tmp/bootmenu/httpd.pid /tmp/http_watch.pid
hp76=$(cat /tmp/http_watch.pid 2>/dev/null || true)
[ -n "$hp76" ] && kill -0 "$hp76" 2>/dev/null \
  && echo "PASS rc=76 + http=1 started httpd before standby (pid $hp76)" \
  || { echo "FAIL rc=76 + http=1 httpd not running before standby"; fail=1; }
if [ "$has_real_httpd" = 1 ]; then
  /usr/bin/python3 - <<'PY' || fail=1
import json, urllib.request
with urllib.request.urlopen("http://127.0.0.1:8080/cgi-bin/status.cgi", timeout=5) as r:
    assert r.status == 200
    assert "state" in json.loads(r.read().decode("utf-8"))
print("PASS default http_port=8080 served status.cgi before rc=76 standby")
PY
fi
sh $CTL run saver
wait_for "the panel's standby returned" /tmp/bootmenu/run.log 30
check "rc=76 stopped http before umount" "UMOUNT_STICK target=$S httpd_pid_file=0 httpd_alive=0" /tmp/umount_order.log
[ -n "$hp76" ] && ! kill -0 "$hp76" 2>/dev/null && [ ! -f /tmp/bootmenu/httpd.pid ] \
  && echo "PASS rc=76 stop_http terminated httpd.pid" || { echo "FAIL rc=76 httpd.pid still alive or present"; fail=1; }
grep -q " $S " /proc/mounts && { echo "FAIL rc=76 left stick mounted"; fail=1; } || echo "PASS rc=76 unmounted stick cleanly"

# (a2) rc=9 poweroff standby with http=1 on default port 8080
stop_runner_clean
remount_stick
killall -TERM EP085_Main_R 2>/dev/null || true
sleep 1
killall -KILL EP085_Main_R 2>/dev/null || true
mkdir -p /tmp/iso_pwr_http && cp -R /work/iso/. /tmp/iso_pwr_http/
mv /tmp/iso_pwr_http/bootmenu /tmp/iso_pwr_http/bootmenu.real
cat > /tmp/iso_pwr_http/bootmenu <<'PWRHTTP'
#!/bin/sh
case " $* " in
  *" --render x11 "*|*" --render fb "*)
    i=0
    while [ ! -s /tmp/bootmenu/httpd.pid ] && [ $i -lt 15 ]; do sleep 1; i=$((i+1)); done
    [ -s /tmp/bootmenu/httpd.pid ] && cp /tmp/bootmenu/httpd.pid /tmp/http_watch.pid
    exit 9
    ;;
esac
exec /tmp/iso_pwr_http/bootmenu.real "$@"
PWRHTTP
chmod 0755 /tmp/iso_pwr_http/bootmenu
rm -f $B/poweroff $B/halt
printf '#!/bin/sh\necho "$0" > /tmp/poweroff.called\n' > $B/poweroff
cp $B/poweroff $B/halt
chmod 0755 $B/poweroff $B/halt
printf 'ssh=0\nhttp=1\n' > $S/bootmenu.conf
rm -f $S/bootmenu.log /tmp/umount_order.log /tmp/http_watch.pid /tmp/poweroff.called
sh /tmp/iso_pwr_http/autoexec.sh $S
wait_for "runner: session over" /tmp/bootmenu/run.log 25
i=0; while [ ! -f /tmp/poweroff.called ] && [ $i -lt 15 ]; do sleep 1; i=$((i+1)); done
hp9=$(cat /tmp/http_watch.pid 2>/dev/null || true)
[ -n "$hp9" ] && echo "PASS rc=9 + http=1 observed live httpd before poweroff (pid $hp9)" \
  || { echo "FAIL rc=9 + http=1 httpd never started"; fail=1; }
check "rc=9 stopped http before umount" "UMOUNT_STICK target=$S httpd_pid_file=0 httpd_alive=0" /tmp/umount_order.log
[ -n "$hp9" ] && ! kill -0 "$hp9" 2>/dev/null && [ ! -f /tmp/bootmenu/httpd.pid ] \
  && echo "PASS rc=9 stop_http terminated httpd.pid" || { echo "FAIL rc=9 httpd.pid still alive or present"; fail=1; }
grep -q " $S " /proc/mounts && { echo "FAIL rc=9 + http=1 left stick mounted"; fail=1; } || echo "PASS rc=9 + http=1 unmounted stick cleanly"
[ -f /tmp/poweroff.called ] && echo "PASS rc=9 + http=1 invoked poweroff/halt" || { echo "FAIL rc=9 + http=1 did not invoke poweroff/halt"; fail=1; }

rm -rf /tmp/iso_pwr_http /tmp/umount_order.log /tmp/http_watch.pid /tmp/poweroff.called $B/umount $B/poweroff $B/halt
ln -sf /work/bin/busybox $B/umount
ln -sf /work/bin/busybox $B/poweroff
ln -sf /work/bin/busybox $B/halt
[ "$has_real_httpd" = 0 ] && rm -f $B/httpd
rm -f /dev/fakestick
exit $fail
TEST

# 1) the programs, built in the container (its C library is the one they run against)
docker run --rm --user "$(id -u):$(id -g)" -v "$here":/src:ro -v "$work":/work "$image" sh -c '
  set -e
  mkdir -p /work/iso /work/apps /work/vol
  cc -std=gnu99 -O2 -DBM_DEV_HOST -o /work/iso/bootmenu /src/src/*.c -ldl -lm
  cc -O2 -o /work/apps/hello /work/hello.c
  cc -O2 -o /work/apps/crashy /work/crashy.c
  cc -O2 -o /work/apps/saver /work/saver.c
  cc -O2 -Wl,--disable-new-dtags -Wl,-rpath,/usr/X11R6/lib/:/home/iMX6/ltib/rootfs/usr/lib/ -o /work/apps/fakefw /work/fakefw.c'
# 2) encrypted with the throwaway key on the host
python3 "$here/tools/encrypt-app.py" --key "$work/test.key" "$work/apps/hello" --out "$work/apps/secret.enc" >/dev/null
python3 "$here/tools/encrypt-app.py" --key "$work/test.key" "$work/apps/fakefw" --out "$work/apps/my_fw" >/dev/null
# 3) the test, as root in a container standing in for the unit
docker run --rm --cap-add SYS_ADMIN --security-opt apparmor=unconfined --security-opt seccomp=unconfined \
  -v "$here":/src:ro -v "$work":/work "$image" sh -c '
  set -e
  cp /work/apps/hello /work/iso/apps/hello/hello
  printf "name=Hello\nargs=--demo\n" > /work/iso/apps/hello/app.ini
  rm -rf /vol; ln -s /work/vol /vol
  rc=0; /work/bin/busybox sh /work/test.sh || rc=$?
  chown -R '"$(id -u):$(id -g)"' /work; exit $rc'
