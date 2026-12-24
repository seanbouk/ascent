"""Serve the repo root on http://localhost:8642 for the EmulatorJS test page (tools/web/)."""
import functools, http.server, pathlib
root = pathlib.Path(__file__).resolve().parents[2]
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(root))
print('open http://localhost:8642/tools/web/')
http.server.ThreadingHTTPServer(('127.0.0.1', 8642), handler).serve_forever()
