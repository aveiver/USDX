"""Feeds Sunshine's virtual keyboard/mouse into the Xvfb screen.

Xvfb only listens to X's own XTest input, not to /dev/input. Sunshine (Moonlight)
creates its keyboard and mouse as uinput devices, so nothing the player types or
clicks would reach the game. This reads those devices and replays the events
through XTest.

Only devices created through uinput (their sysfs path is under
/devices/virtual/input/) are used, so real host devices are never touched.
Gamepads are left alone: the game reads them directly through SDL.
"""
import os
import selectors
import sys
import time

from evdev import InputDevice, ecodes as e

DEVICES_FILE = "/proc/bus/input/devices"
BUTTONS = {e.BTN_LEFT: 1, e.BTN_MIDDLE: 2, e.BTN_RIGHT: 3}


def log(msg):
    print("[inputbridge] " + msg, flush=True)


def virtual_event_nodes(text):
    """Event node paths of uinput-created devices in /proc/bus/input/devices."""
    nodes = []
    for block in text.split("\n\n"):
        sysfs, handlers = "", ""
        for line in block.splitlines():
            if line.startswith("S: Sysfs="):
                sysfs = line[len("S: Sysfs="):]
            elif line.startswith("H: Handlers="):
                handlers = line[len("H: Handlers="):]
        if "/devices/virtual/input/" not in sysfs:
            continue
        for h in handlers.split():
            if h.startswith("event"):
                nodes.append("/dev/input/" + h)
    return nodes


def classify(dev):
    """'keyboard', 'mouse', 'absmouse' or None (gamepad, touch, pen, other)."""
    caps = dev.capabilities()
    keys = set(caps.get(e.EV_KEY, []))
    rels = set(caps.get(e.EV_REL, []))
    abss = {code for code, _ in caps.get(e.EV_ABS, [])}
    if e.BTN_SOUTH in keys or e.BTN_GAMEPAD in keys:
        return None
    if abss & {e.ABS_MT_POSITION_X, e.ABS_MT_SLOT}:
        return None
    if e.REL_X in rels and e.REL_Y in rels:
        return "mouse"
    if e.ABS_X in abss and e.ABS_Y in abss and e.BTN_LEFT in keys:
        return "absmouse"
    if e.KEY_A in keys and e.KEY_ENTER in keys:
        return "keyboard"
    return None


class Translator:
    """Turns evdev events into calls on an injector (see XInjector)."""

    def __init__(self, inj, kind, absmax=(1, 1)):
        self.inj, self.kind, self.absmax = inj, kind, absmax
        self.dx = self.dy = 0
        self.ax = self.ay = None

    def feed(self, ev):
        if ev.type == e.EV_KEY and ev.value in (0, 1):
            if ev.code in BUTTONS:
                self.inj.button(BUTTONS[ev.code], ev.value == 1)
            elif ev.code < 256:
                self.inj.key(ev.code + 8, ev.value == 1)
        elif ev.type == e.EV_REL:
            if ev.code == e.REL_X:
                self.dx += ev.value
            elif ev.code == e.REL_Y:
                self.dy += ev.value
            elif ev.code == e.REL_WHEEL and ev.value:
                self.inj.click(4 if ev.value > 0 else 5)
            elif ev.code == e.REL_HWHEEL and ev.value:
                self.inj.click(7 if ev.value > 0 else 6)
        elif ev.type == e.EV_ABS:
            if ev.code == e.ABS_X:
                self.ax = ev.value / max(self.absmax[0], 1)
            elif ev.code == e.ABS_Y:
                self.ay = ev.value / max(self.absmax[1], 1)
        elif ev.type == e.EV_SYN:
            if self.dx or self.dy:
                self.inj.move_rel(self.dx, self.dy)
                self.dx = self.dy = 0
            if self.ax is not None and self.ay is not None:
                self.inj.move_abs(self.ax, self.ay)
                self.ax = self.ay = None
            self.inj.flush()


class XInjector:
    def __init__(self, display_name):
        from Xlib import X, display
        from Xlib.ext import xtest
        self.X, self.xtest = X, xtest
        self.d = display.Display(display_name)
        geom = self.d.screen().root.get_geometry()
        self.w, self.h = geom.width, geom.height

    def _fake(self, kind, detail=0, x=0, y=0):
        self.xtest.fake_input(self.d, kind, detail, x=x, y=y)

    def key(self, keycode, down):
        self._fake(self.X.KeyPress if down else self.X.KeyRelease, keycode)

    def button(self, n, down):
        self._fake(self.X.ButtonPress if down else self.X.ButtonRelease, n)

    def click(self, n):
        self.button(n, True)
        self.button(n, False)

    def move_rel(self, dx, dy):
        self._fake(self.X.MotionNotify, 1, dx, dy)

    def move_abs(self, fx, fy):
        self._fake(self.X.MotionNotify, 0, int(fx * (self.w - 1)), int(fy * (self.h - 1)))

    def flush(self):
        self.d.sync()


def main():
    inj = XInjector(os.environ.get("DISPLAY", ":0"))
    sel = selectors.DefaultSelector()
    open_nodes = {}
    next_scan = 0.0
    log("started (screen %dx%d)" % (inj.w, inj.h))
    while True:
        now = time.time()
        if now >= next_scan:
            next_scan = now + 1.0
            try:
                wanted = set(virtual_event_nodes(open(DEVICES_FILE).read()))
            except OSError as ex:
                log("cannot read %s: %s" % (DEVICES_FILE, ex))
                wanted = set()
            for gone in set(open_nodes) - wanted:
                dev = open_nodes.pop(gone)[0]
                try:
                    sel.unregister(dev)
                    dev.close()
                except Exception:
                    pass
            for path in wanted - set(open_nodes):
                try:
                    dev = InputDevice(path)
                    kind = classify(dev)
                    if kind is None:
                        open_nodes[path] = (dev, None)  # remember, don't retry
                        log("ignoring %s (%s)" % (path, dev.name))
                        continue
                    absmax = (1, 1)
                    if kind == "absmouse":
                        info = dict(dev.capabilities()[e.EV_ABS])
                        absmax = (info[e.ABS_X].max, info[e.ABS_Y].max)
                    tr = Translator(inj, kind, absmax)
                    open_nodes[path] = (dev, tr)
                    sel.register(dev, selectors.EVENT_READ, tr)
                    log("using %s as %s (%s)" % (path, kind, dev.name))
                except PermissionError:
                    log("no permission for %s - is the container in the input group?" % path)
                    open_nodes.pop(path, None)
                    next_scan = now + 5.0
                except OSError:
                    open_nodes.pop(path, None)
        for key, _ in sel.select(timeout=0.5):
            try:
                for ev in key.fileobj.read():
                    key.data.feed(ev)
            except OSError:
                try:
                    sel.unregister(key.fileobj)
                except Exception:
                    pass


if __name__ == "__main__":
    while True:
        try:
            main()
        except Exception as ex:  # keep the bridge alive across oddities
            log("restarting after error: %r" % (ex,))
            time.sleep(2)
