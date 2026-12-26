#!/system/bin/sh
# Runs at every boot (Magisk service.d): does what DEMO "first button" does.
until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 2; done
sleep 15
M=0
[ "$(settings get global p1_security_trans_mode)" = "1" ] && M=1
for i in 1 2 3; do
  am broadcast -a security.action.set_mode_success -p com.android.systemui --ei mode $M
  am broadcast -a security.action.set_mode_success -p com.android.settings --ei mode $M
  sleep 20
done
