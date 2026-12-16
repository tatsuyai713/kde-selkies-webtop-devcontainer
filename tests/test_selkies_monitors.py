"""Exercise the installed ws_handler with fake stats collectors, without a GPU."""
import asyncio
import runpy
import sys
import tempfile
from unittest.mock import patch as mock_patch
from pathlib import Path
from types import SimpleNamespace

patch = runpy.run_path(str(Path(__file__).resolve().parents[1] /
                           "files/ubuntu-root/usr/local/bin/patch-selkies-gpu-stats.py"))


async def check(path):
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp) / "selkies.py"
        target.write_bytes(Path(path).read_bytes())
        with mock_patch.dict(patch["main"].__globals__, find_selkies_py=lambda: str(target)):
            patch["main"]()
            source = target.read_text()
            patch["main"]()
            assert target.read_text() == source
    compile(source, str(path), "exec")
    start = source.index("        # Connection-scoped Selkies monitors")
    setup = source[start:source.index("            if PULSEAUDIO_AVAILABLE:", start)]
    end = source.index("            self.last_start_video_request_times.pop(websocket, None)", start)
    cleanup = source[source.rindex("        finally:", start, end):end]
    active = set()

    async def monitor(*args, **kwargs):
        task = asyncio.current_task()
        active.add(task)
        try:
            await asyncio.Event().wait()
        finally:
            active.remove(task)

    env = dict(asyncio=asyncio, GPU_ID_DEFAULT=0, _selkies_gpu_stats_enabled=lambda: enabled,
               _collect_gpu_stats_ws=monitor, _collect_system_stats_ws=monitor,
               _collect_network_stats_ws=monitor, _send_stats_periodically_ws=monitor)
    exec("async def handle(self, websocket):\n" + setup +
         "            await websocket.wait()\n" + cleanup, env)
    server = SimpleNamespace(app=SimpleNamespace())
    for enabled in (True, False):
        count = 4 if enabled else 3
        permanent = asyncio.create_task(env["handle"](server, asyncio.Event()))
        for i in range(100):
            done = asyncio.Event()
            client = asyncio.create_task(env["handle"](server, done))
            await asyncio.sleep(0)
            await asyncio.sleep(0)
            assert len(active) == count * 2
            if i % 2:
                client.cancel()
            else:
                done.set()
            outcome, = await asyncio.gather(client, return_exceptions=True)
            assert isinstance(outcome, asyncio.CancelledError) if i % 2 else outcome is None
            assert len(active) == count
        permanent.cancel()
        await asyncio.gather(permanent, return_exceptions=True)
        assert not active
    print(path, "200 reconnects passed")


if __name__ == "__main__":
    if not sys.argv[1:]:
        raise SystemExit("Usage: python3 tests/test_selkies_monitors.py PATH_TO_SELKIES_PY [...]")
    for filename in sys.argv[1:]:
        asyncio.run(check(filename))
