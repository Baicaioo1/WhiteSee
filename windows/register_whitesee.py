"""One-click helper to register WhiteSee.exe into Windows Explorer context menu & Open With."""

from picview.core.win_integration import register_context_menu_and_openwith

if __name__ == "__main__":
    ok, msg = register_context_menu_and_openwith()
    print(msg)
    raise SystemExit(0 if ok else 1)
