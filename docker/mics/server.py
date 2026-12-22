"""Phone-as-microphone bridge.

Phones open https://<nas>:8443, grab the mic with getUserMedia and stream
16-bit 48 kHz mono PCM over a WebSocket. Each slot is written to a FIFO that
PulseAudio exposes as a source (module-pipe-source), so USDX sees "Phone mic N".
"""
import asyncio, os, ssl, sys
from aiohttp import web, WSMsgType, ClientSession, ClientTimeout

SLOTS = 4
PIPE_DIR = os.environ.get("MIC_PIPE_DIR", "/tmp/phonemics")
HERE = os.path.dirname(os.path.abspath(__file__))
busy = set()


def open_pipe(slot):
    path = f"{PIPE_DIR}/phone{slot}.pipe"
    # O_RDWR so open() never blocks/fails when PulseAudio isn't reading yet.
    return os.open(path, os.O_RDWR | os.O_NONBLOCK)


async def index(request):
    return web.FileResponse(os.path.join(HERE, "index.html"))


async def ws_handler(request):
    slot = int(request.query.get("slot", "1"))
    if not 1 <= slot <= SLOTS:
        return web.Response(status=400, text="bad slot")
    if slot in busy:
        return web.Response(status=409, text="slot in use")
    ws = web.WebSocketResponse(max_msg_size=1 << 20)
    await ws.prepare(request)
    busy.add(slot)
    fd = open_pipe(slot)
    try:
        async for msg in ws:
            if msg.type == WSMsgType.BINARY:
                try:
                    os.write(fd, msg.data)
                except BlockingIOError:
                    pass  # reader behind: drop audio rather than build latency
    finally:
        os.close(fd)
        busy.discard(slot)
    return ws


async def pitch_page(request):
    return web.FileResponse(os.path.join(HERE, "pitch.html"))


async def pitch_js(request):
    return web.FileResponse(os.path.join(HERE, "pitch.js"))


_main_port = [None]


async def pitch_frames(request):
    """Phone pitch frames -> the queue server's /api/pitch (same container)."""
    body = await request.read()
    if len(body) > 20000:
        return web.Response(status=413)
    ports = [_main_port[0]] if _main_port[0] else (
        [int(os.environ["KARAOKE_PORT"])] if os.environ.get("KARAOKE_PORT") else [80, 8080])
    async with ClientSession(timeout=ClientTimeout(total=1.5)) as sess:
        for port in ports:
            try:
                async with sess.post("http://127.0.0.1:%d/api/pitch" % port, data=body,
                                     headers={"Content-Type": "application/json"}) as r:
                    if r.status == 200:
                        _main_port[0] = port
                        return web.Response(text="ok")
            except Exception:
                continue
    return web.Response(status=502, text="queue server not reachable")


def make_app():
    app = web.Application()
    app.router.add_get("/pitch", pitch_page)
    app.router.add_get("/pitch.js", pitch_js)
    app.router.add_post("/pitch-frames", pitch_frames)
    app.router.add_get("/", index)
    app.router.add_get("/ws", ws_handler)
    return app


if __name__ == "__main__":
    cert, key = sys.argv[1], sys.argv[2]
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    web.run_app(make_app(), port=int(os.environ.get("MIC_PORT", "8443")),
                ssl_context=ctx, print=None)
