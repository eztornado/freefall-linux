#!/usr/bin/env python3
"""Freefall input helper: sesión RemoteDesktop del portal de freedesktop.

Flujo: Register(app id) → CreateSession → SelectDevices(keyboard+pointer)
→ Start (el usuario acepta el diálogo de GNOME una vez) → luego escucha
operaciones JSON por stdin y responde ok/err por stdout.

Operaciones (una línea JSON cada una):
  {"op":"move","x":100,"y":200}          posición lógica global
  {"op":"button","code":272,"down":true} 272=izq 273=der 274=medio
  {"op":"axis","dx":0,"dy":-3}           scroll
  {"op":"key","keysym":97,"down":true}   keysym X11
  {"op":"click","x":..,"y":..,"code":272,"count":1}
  {"op":"type","text":"hola"}            teclea texto (unicode keysyms)
  {"op":"combo","keys":["ctrl","t"]}     pulsa y suelta en orden
  {"op":"drag","x1":..,"y1":..,"x2":..,"y2":..}
  {"op":"wait","ms":200}

Respuesta por línea: {"ok":true} o {"ok":false,"error":"..."}
"""
import json
import os
import sys
import time

import gi

gi.require_version("Gio", "2.0")
gi.require_version("GLib", "2.0")
from gi.repository import Gio, GLib

PORTAL = "org.freedesktop.portal.Desktop"
DESKTOP = "/org/freedesktop/portal/desktop"
BUS = Gio.bus_get_sync(Gio.BusType.SESSION, None)

MODS = {
    "ctrl": 0xFFE3, "control": 0xFFE3, "shift": 0xFFE1, "alt": 0xFFE9,
    "super": 0xFFEB, "meta": 0xFFEB, "cmd": 0xFFEB, "win": 0xFFEB,
}
KEYS = {
    "enter": 0xFF0D, "return": 0xFF0D, "tab": 0xFF09, "esc": 0xFF1B,
    "escape": 0xFF1B, "backspace": 0xFF08, "delete": 0xFFFF,
    "space": 0x20, "up": 0xFF52, "down": 0xFF54, "left": 0xFF51,
    "right": 0xFF53, "pageup": 0xFF55, "pagedown": 0xFF56,
    "home": 0xFF50, "end": 0xFF57, "f1": 0xFFBE, "f2": 0xFFBF,
    "f3": 0xFFC0, "f4": 0xFFC1, "f5": 0xFFC2, "f6": 0xFFC3, "f7": 0xFFC4,
    "f8": 0xFFC5, "f9": 0xFFC6, "f10": 0xFFC7, "f11": 0xFFC8, "f12": 0xFFC9,
}


def keysym_of(name: str):
    n = name.strip().lower()
    if n in MODS:
        return MODS[n]
    if n in KEYS:
        return KEYS[n]
    if len(n) == 1:
        cp = ord(n if not n.isupper() else n.lower())
        return cp if cp < 128 else (0x01000000 | cp)
    return None


def unwrap(v):
    if hasattr(v, "unpack"):
        return v.unpack()
    return v


def call_request(method: str, fmt: str, values: list, timeout_s: int = 120):
    """Llama a un método del portal con el patrón Request. El path del
    request es determinista (sender/token), así que se suscribe ANTES de
    llamar: sin carrera con la señal Response."""
    iface = ("org.freedesktop.portal.ScreenCast"
             if method in ("SelectSources",)
             else "org.freedesktop.portal.RemoteDesktop")
    token = f"ff{time.monotonic_ns()}"

    def _vwrap(d):
        out = {}
        for k, v in d.items():
            if isinstance(v, GLib.Variant):
                out[k] = v
            elif isinstance(v, bool):
                out[k] = GLib.Variant("b", v)
            elif isinstance(v, int):
                out[k] = GLib.Variant("u", v)
            else:
                out[k] = GLib.Variant("s", str(v))
        return out

    vals = list(values)
    for i in range(len(vals) - 1, -1, -1):
        if isinstance(vals[i], dict):
            d = {**vals[i], "handle_token": token}
            vals[i] = GLib.Variant("a{sv}", _vwrap(d))
            break
    b = GLib.VariantBuilder(GLib.VariantType(fmt))
    for v in vals:
        if isinstance(v, GLib.Variant):
            b.add_value(v)
        elif isinstance(v, str):
            b.add_value(GLib.Variant("s", v))
        else:
            b.add_value(v)
    var = b.end()

    sender = BUS.get_unique_name().replace(":", "").replace(".", "_")
    req_path = f"{DESKTOP}/request/{sender}/{token}"
    result = {}
    done = False
    loop = GLib.MainLoop.new(None, False)

    def on_response(conn, snd, path, iface_, signal, params):
        nonlocal done
        done = True
        code, results = params
        results = unwrap(results)
        result.update(dict(results) if code == 0 else {"error": f"portal: {code}"})
        loop.quit()

    sub = BUS.signal_subscribe(
        None, "org.freedesktop.portal.Request", "Response", req_path, None,
        Gio.DBusSignalFlags.NONE, on_response)

    BUS.call_sync(PORTAL, DESKTOP, iface, method, var, None,
                  Gio.DBusCallFlags.NONE, -1, None)
    timer = GLib.timeout_add_seconds(timeout_s, lambda: loop.quit() or True)
    loop.run()
    if not done:
        result = {"error": "timeout esperando Response"}
    GLib.source_remove(timer)
    BUS.signal_unsubscribe(sub)
    return result


def register_app_id(app_id: str):
    """Registra el app id (debe existir un .desktop con ese basename):
    los portales modernos lo exigen y sin él GNOME aborta."""
    try:
        b = GLib.VariantBuilder(GLib.VariantType("(sa{sv})"))
        b.add_value(GLib.Variant("s", app_id))
        b.add_value(GLib.Variant("a{sv}", {}))
        BUS.call_sync(PORTAL, DESKTOP, "org.freedesktop.host.portal.Registry",
                      "Register", b.end(), None, Gio.DBusCallFlags.NONE,
                      5000, None)
    except Exception:
        pass  # mejor esfuerzo: portales viejos no lo tienen


class Session:
    def __init__(self, app_id: str = None):
        app_id = app_id or os.environ.get("FF_APP_ID") or "freefall"
        if os.environ.get("FF_NO_REGISTER") != "1":
            register_app_id(app_id)
        r = call_request("CreateSession", "(a{sv})",
                         [{"session_handle_token": "freefall_input"}])
        h = unwrap(r.get("session_handle") or r.get("session"))
        self.handle = str(h) if h else None
        if not self.handle:
            raise RuntimeError(f"sin session_handle: {r}")

        r = call_request("SelectDevices", "(oa{sv})",
                         [GLib.Variant("o", self.handle), {}])
        if "error" in r:
            raise RuntimeError(f"SelectDevices: {r['error']}")

        # Sesión combinada: también pedimos pantalla (ScreenCast) para tener
        # un stream válido al que referir las posiciones absolutas del puntero.
        # persist_mode + restore_token: GNOME recuerda la concesión entre
        # sesiones (una sola vez que el usuario la acepta).
        # Nota: persist_mode no está permitido en sesiones RemoteDesktop
        # combinadas; la concesión se recuerda por el almacén del portal.
        r = call_request("SelectSources", "(oa{sv})",
                         [GLib.Variant("o", self.handle),
                          {"types": 1, "multiple": GLib.Variant("b", True)}])
        if "error" in r:
            raise RuntimeError(f"SelectSources: {r['error']}")

        r = call_request("Start", "(osa{sv})",
                         [GLib.Variant("o", self.handle), "", {}])
        if "error" in r:
            raise RuntimeError(f"Start: {r['error']}")
        self.devices = r.get("devices", 3)
        # streams: [{id, position, size, ...}] — usamos el primero
        streams = r.get("streams") or []
        if hasattr(streams, "unpack"):
            streams = streams.unpack()
        # Cada stream: (node_pw, {id (indice para Notify), position, size})
        self.streams = []  # [(sid, ox, oy, w, h)]
        for st in streams:
            props = st[1] if isinstance(st, (tuple, list)) and len(st) == 2 and isinstance(st[1], dict) else st
            if hasattr(props, "unpack"):
                props = props.unpack()
            sid = int(props.get("id", 0))
            pos = props.get("position", (0, 0))
            size = props.get("size", (1920, 1080))
            self.streams.append((sid, float(pos[0]), float(pos[1]),
                                 float(size[0]), float(size[1])))
        self.restore_token = ""
        # Puntero global por uinput (si /dev/uinput es accesible): alcanza
        # todos los monitores sin diálogos. El portal queda para el teclado.
        self.ui = None
        try:
            ui = UInput()
            # prueba de eficacia: mutter ignora uinput en algunas configs;
            # si un empujón no mueve el cursor, volvemos al portal.
            cur = _x11_pointer()
            if cur is not None:
                ui.rel(3, 0)
                _time.sleep(0.2)
                now = _x11_pointer()
                if now is not None and abs(now[0] - cur[0]) >= 2:
                    self.ui = ui  # uinput vivo: control global real
                else:
                    ui.close()
            else:
                self.ui = ui  # sin telemetría X11: esperamos que funcione
        except Exception:
            pass
        rt = r.get("restore_token") if isinstance(r, dict) else None
        if rt is not None and hasattr(rt, "unpack"):
            rt = rt.unpack()
        if rt:
            self.restore_token = str(rt)
        self.t = 0
        self.rd = "org.freedesktop.portal.RemoteDesktop"

    def _t(self) -> int:
        self.t += 8
        return self.t

    def notify(self, method: str, fmt: str, values):
        # construcción explícita con tipos hijo de fmt (u/d/i/b)
        import re
        b = GLib.VariantBuilder(GLib.VariantType(f"(oa{{sv}}{fmt})"))
        b.add_value(GLib.Variant("o", self.handle))
        b.add_value(GLib.Variant("a{sv}", {}))
        for t, v in zip(re.findall(r"[udib]", fmt), values):
            b.add_value(GLib.Variant(t, v))
        BUS.call_sync(PORTAL, DESKTOP, self.rd, method, b.end(), None,
                      Gio.DBusCallFlags.NONE, 5000, None)

    def move(self, x: float, y: float):
        # x,y globales. Preferente: uinput (físico, todos los monitores)
        # guiado por la posición global que XWayland exporta.
        if self.ui is not None:
            cur = _x11_pointer()
            if cur is not None:
                self.ui.rel(x - cur[0], y - cur[1])
                _time.sleep(0.01)
                return
        # sin uinput: portal (limitado al monitor compartido)
        try:
            sid, sx, sy = self._route(x, y)
        except RuntimeError as e:
            raise PortalError(str(e))
        self.notify("NotifyPointerMotionAbsolute", "udd", [sid, sx, sy])

    def _route(self, x: float, y: float):
        for sid, ox, oy, w, h in self.streams:
            if ox <= x < ox + w and oy <= y < oy + h:
                return sid, x - ox, y - oy
        raise RuntimeError(
            f"({x:.0f},{y:.0f}) está en un monitor NO compartido: "
            "reconcede el permiso y selecciona todas las pantallas")

    def button(self, code: int, down: bool):
        if self.ui is not None:
            self.ui.button(code, down)
            return
        self.notify("NotifyPointerButton", "iu", [code, 1 if down else 0])

    def axis(self, dx: float, dy: float):
        if self.ui is not None:
            steps = max(1, int(abs(dy))) if dy else 0
            for _ in range(steps):
                self.ui.wheel(-1 if dy < 0 else 1)
                _time.sleep(0.02)
            return
        self.notify("NotifyPointerAxis", "dd", [dx, dy])
        if dy:
            self.notify("NotifyPointerAxisDiscrete", "ui", [0, int(dy)])

    def key(self, keysym: int, down: bool):
        self.notify("NotifyKeyboardKeysym", "iu", [keysym, 1 if down else 0])



# ---------------------------------------------------------------- uinput
# Motor de puntero a nivel kernel: mutter lo trata como ratón físico.
# Global en Wayland (todos los monitores), sin diálogos.
import fcntl
import struct
import time as _time

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_SET_RELBIT = 0x40045566
UI_DEV_SETUP = 0x405c5503
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502

EV_SYN = 0
EV_KEY = 1
EV_REL = 2
REL_X = 0
REL_Y = 1
REL_WHEEL = 8
BTN_LEFT = 272
BTN_RIGHT = 273
BTN_MIDDLE = 274

# códigos evdev para combos
EVKEY = {
    0xFFE3: 29, 0xFFE1: 42, 0xFFE9: 56, 0xFFEB: 125,
    0xFF0D: 28, 0xFF09: 15, 0xFF1B: 1, 0xFF08: 14, 0xFFFF: 111,
    0xFF52: 103, 0xFF54: 108, 0xFF51: 105, 0xFF53: 106,
    0xFF55: 104, 0xFF56: 109, 0xFF50: 102, 0xFF57: 107,
    0x0020: 57,
}


def _evkey(keysym: int):
    if keysym in EVKEY:
        return EVKEY[keysym]
    if 0x21 <= keysym <= 0x7E:  # ASCII visible -> evdev
        c = chr(keysym)
        lower = c.lower()
        rows = "1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm"
        for row, base in zip(rows, (2, 16, 30, 44)):
            if lower in row:
                code = base + row.index(lower)
                return code
        if lower == "-":
            return 12
        if lower == "=":
            return 13
        if c == " ":
            return 57
    return None


class UInput:
    def __init__(self):
        self.fd = os.open("/dev/uinput", os.O_WRONLY)
        for bit, arg in ((UI_SET_EVBIT, EV_SYN), (UI_SET_EVBIT, EV_KEY),
                         (UI_SET_EVBIT, EV_REL),
                         (UI_SET_RELBIT, REL_X), (UI_SET_RELBIT, REL_Y),
                         (UI_SET_RELBIT, REL_WHEEL),
                         (UI_SET_KEYBIT, BTN_LEFT), (UI_SET_KEYBIT, BTN_RIGHT),
                         (UI_SET_KEYBIT, BTN_MIDDLE)):
            fcntl.ioctl(self.fd, bit, arg)
        # teclas comunes (combos)
        for code in set(EVKEY.values()) | set(range(16, 52)):
            try:
                fcntl.ioctl(self.fd, UI_SET_KEYBIT, code)
            except OSError:
                pass
        # setup moderno: id + nombre (sin esto, UI_DEV_CREATE da EINVAL)
        setup = struct.pack("<4H80sI", 3, 0x1, 0x1, 1, b"freefall-input", 0)
        fcntl.ioctl(self.fd, UI_DEV_SETUP, setup)
        fcntl.ioctl(self.fd, UI_DEV_CREATE)

    def _emit(self, t, c, v):
        os.write(self.fd, struct.pack("LLhhi", 0, 0, t, c, v))

    def _syn(self):
        self._emit(EV_SYN, 0, 0)

    def rel(self, dx, dy):
        if dx:
            self._emit(EV_REL, REL_X, int(dx))
            self._syn()
        if dy:
            self._emit(EV_REL, REL_Y, int(dy))
            self._syn()

    def button(self, code, down):
        self._emit(EV_KEY, code, 1 if down else 0)
        self._syn()

    def wheel(self, steps):
        self._emit(EV_REL, REL_WHEEL, int(steps))
        self._syn()

    def close(self):
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
            os.close(self.fd)
        except Exception:
            pass


def _x11_pointer():
    """Posición global real del puntero (XWayland la expora entera)."""
    try:
        from Xlib import display
        d = display.Display()
        p = d.screen().root.query_pointer()
        return float(p.root_x), float(p.root_y)
    except Exception:
        return None


class PortalError(RuntimeError):
    pass


def handle_op(s: Session, op: dict) -> dict:
    kind = op.get("op")
    try:
        if kind == "move":
            s.move(op["x"], op["y"])
        elif kind == "button":
            s.button(op.get("code", 272), op.get("down", True))
        elif kind == "axis":
            s.axis(op.get("dx", 0.0), op.get("dy", 0.0))
        elif kind == "key":
            s.key(op["keysym"], op.get("down", True))
        elif kind == "click":
            s.move(op["x"], op["y"])
            time.sleep(0.03)
            code = op.get("code", 272)
            for _ in range(max(1, op.get("count", 1))):
                s.button(code, True)
                time.sleep(0.03)
                s.button(code, False)
                time.sleep(0.05)
        elif kind == "double":
            s.move(op["x"], op["y"])
            time.sleep(0.03)
            for _ in range(2):
                s.button(272, True)
                time.sleep(0.03)
                s.button(272, False)
                time.sleep(0.05)
        elif kind == "drag":
            s.move(op["x1"], op["y1"])
            time.sleep(0.05)
            s.button(272, True)
            time.sleep(0.08)
            s.move(op["x2"], op["y2"])
            time.sleep(0.08)
            s.button(272, False)
        elif kind == "type":
            for ch in op.get("text", ""):
                cp = ord(ch)
                ks = cp if cp < 128 else (0x01000000 | cp)
                s.key(ks, True)
                time.sleep(0.012)
                s.key(ks, False)
                time.sleep(0.012)
        elif kind == "combo":
            downs = []
            for name in op.get("keys", []):
                ks = name if isinstance(name, int) else keysym_of(str(name))
                if ks is None:
                    return {"ok": False, "error": f"tecla desconocida: {name}"}
                s.key(ks, True)
                downs.append(ks)
                time.sleep(0.02)
            for ks in reversed(downs):
                s.key(ks, False)
                time.sleep(0.02)
        elif kind == "wait":
            time.sleep(op.get("ms", 100) / 1000.0)
        else:
            return {"ok": False, "error": f"op desconocida: {kind}"}
        return {"ok": True}
    except PortalError as e:
        return {"ok": False, "error": str(e)[:160]}
    except GLib.GError as e:
        msg = str(e)
        if "Invalid position" in msg:
            msg = "posición fuera de los monitores compartidos"
        return {"ok": False, "error": msg[:160]}
    except Exception as e:
        return {"ok": False, "error": str(e)[:120]}


def main():
    try:
        s = Session()
        sys.stdout.write(json.dumps({"ready": True, "devices": s.devices,
                                     "session": s.handle,
                                     "restore_token": s.restore_token or "",
                                     "monitors": [list(t) for t in s.streams]}) + "\n")
        sys.stdout.flush()
    except Exception as e:
        sys.stdout.write(json.dumps({"ready": False, "error": str(e)[:200]}) + "\n")
        sys.stdout.flush()
        return 1

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            op = json.loads(line)
        except Exception:
            sys.stdout.write(json.dumps({"ok": False, "error": "json inválido"}) + "\n")
            sys.stdout.flush()
            continue
        r = handle_op(s, op)
        sys.stdout.write(json.dumps(r) + "\n")
        sys.stdout.flush()
    if s.ui is not None:
        s.ui.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
