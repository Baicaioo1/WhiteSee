"""Safe QThread teardown helpers preventing Qt's 'Destroyed while thread is still running' abort."""

from __future__ import annotations

from PySide6.QtCore import QThread

_RETIRED_THREADS: set[QThread] = set()


def retire_qthread(thread: QThread | None, wait_ms: int = 250) -> None:
    """Cooperatively stop and detach a QThread so parent destruction can never qFatal-abort."""
    if thread is None:
        return
    try:
        cancel = getattr(thread, "cancel", None)
        if callable(cancel):
            cancel()
        thread.requestInterruption()
        thread.quit()
        if thread.isRunning() and wait_ms > 0:
            thread.wait(wait_ms)
        if thread.isRunning():
            thread.setParent(None)
            _RETIRED_THREADS.add(thread)

            def _release(t: QThread = thread) -> None:
                _RETIRED_THREADS.discard(t)
                t.deleteLater()

            thread.finished.connect(_release)
        else:
            thread.deleteLater()
    except RuntimeError:
        pass
