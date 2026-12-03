#!/usr/bin/env python3
"""Live wallpaper: plays /usr/share/ilhanpc/live-wallpaper.mp4 behind all windows (mpv inside a desktop-type window).

  ilhanpc-livewall toggle   switch on/off (works at once)
  ilhanpc-livewall on|off|status
  ilhanpc-livewall run      used by the desktop start script; exit code 3 = could not draw, use the still wallpaper

It uses CPU time (software video decoding on the phone). If apps feel slow, switch it off: the still picture is used instead.
"""
import os
import signal
import subprocess
import sys
import time

VIDEO = "/usr/share/ilhanpc/live-wallpaper.mp4"
OFF = "/root/.livewall_off"
FAILED = "/tmp/.livewall_failed"


def kill_running():
    # the supervisor loop in start.sh notices and chooses the right background again
    subprocess.call(["pkill", "-f", "ilhanpc-livewall run"], stderr=subprocess.DEVNULL)
    subprocess.call(["pkill", "-x", "xfdesktop"], stderr=subprocess.DEVNULL)


def set_flag(off):
    if off:
        open(OFF, "w").close()
    else:
        try:
            os.remove(OFF)
        except OSError:
            pass
        try:
            os.remove(FAILED)
        except OSError:
            pass
    kill_running()


def run():
    import tkinter

    root = tkinter.Tk()
    root.title("ilhanpc-livewall")
    root.configure(bg="black")
    try:
        root.attributes("-type", "desktop")
    except tkinter.TclError:
        root.overrideredirect(True)
    sw, sh = root.winfo_screenwidth(), root.winfo_screenheight()
    root.geometry("%dx%d+0+0" % (sw, sh))
    root.update()
    try:
        root.lower()
    except tkinter.TclError:
        pass
    wid = root.winfo_id()
    time.sleep(0.3)

    state = {"p": None, "t": 0.0, "fails": 0, "code": 0}

    def start():
        cmd = [
            "nice", "-n", "19", "mpv", "--no-config", "--wid=%d" % wid, "--vo=x11", "--hwdec=no", "--no-audio",
            "--loop-file=inf", "--no-osc", "--no-osd-bar", "--osd-level=0", "--no-input-default-bindings",
            "--input-conf=/dev/null", "--no-input-cursor", "--no-input-vo-keyboard", "--no-terminal",
            "--panscan=1.0", "--video-sync=desync", "--framedrop=vo", "--vd-lavc-threads=2", "--vd-lavc-fast",
            "--sws-scaler=fast-bilinear", "--cache=no", "--log-file=/tmp/livewall-mpv.log", "--title=ilhanpc-livewall",
            VIDEO,
        ]
        state["p"] = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        state["t"] = time.time()

    def tick():
        p = state["p"]
        if p is not None and p.poll() is not None:
            state["fails"] = state["fails"] + 1 if time.time() - state["t"] < 8 else 0
            if state["fails"] >= 3:
                state["code"] = 3
                root.quit()
                return
            time.sleep(1)
            start()
        root.after(500, tick)

    def stop(*_a):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    start()
    root.after(500, tick)
    try:
        root.mainloop()
    finally:
        p = state["p"]
        if p is not None and p.poll() is None:
            p.terminate()
    return state["code"]


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "toggle"
    if cmd == "run":
        sys.exit(run())
    if cmd == "status":
        print("Live wallpaper is", "OFF" if os.path.exists(OFF) else "ON")
        return
    if cmd == "toggle":
        cmd = "on" if os.path.exists(OFF) else "off"
    if cmd in ("on", "off"):
        set_flag(cmd == "off")
        print("Live wallpaper switched", cmd.upper() + ".")
        if cmd == "off":
            print("The still wallpaper is used now (change it: right click on the desktop > Desktop Settings).")
        else:
            print("It starts in a moment. Uses CPU: if apps feel slow, switch it off again.")
        if sys.stdin.isatty():
            time.sleep(2)
        return
    print(__doc__)


if __name__ == "__main__":
    main()
