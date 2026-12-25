import http.client
import json
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from server.partake_server import _Cache, allowed_proxy_path, make_server


LISTING = "/Harmony/en/api/Data/GetListViewData?categoryId=-1&fromDate=20260923&endDate=20260923&searchTime=&searchForward=true&order=asc"
EVENT = "/Harmony/en/PowerBrowser/PowerBrowserV2/-1/-1/45806"
UPCOMING = "/Harmony/en/api/Data/GetUpcomingEvents?lastModified="


class FakeUpstreamHandler(BaseHTTPRequestHandler):
    records = []

    def do_GET(self):
        type(self).records.append((self.path, "GET", dict(self.headers)))
        if self.path.startswith("/Harmony/en/api/Data/GetListViewData"):
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            body = b'{"Weeks": []}'
        elif self.path.startswith("/Harmony/en/api/Data/GetUpcomingEvents"):
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            body = b'{"ContentEntityDatas": []}'
        elif self.path == "/en/sitting-calendar/2026":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            body = b"<td class='2026-10-19 chamber-meeting'>"
        elif self.path == EVENT:
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            body = b"<html>event</html>"
        elif self.path.endswith("/-1/-1/99999999"):
            self.send_response(302)
            self.send_header("Location", "/Harmony/en/View/NoEvent")
            body = b""
        elif self.path.endswith("/-1/-1/500"):
            self.send_response(503)
            body = b"unavailable"
        else:
            self.send_response(404)
            body = b"missing"
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


class PartakeServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        FakeUpstreamHandler.records = []
        cls.fake = ThreadingHTTPServer(("127.0.0.1", 0), FakeUpstreamHandler)
        cls.fake_thread = threading.Thread(target=cls.fake.serve_forever, daemon=True)
        cls.fake_thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.fake.shutdown()
        cls.fake.server_close()
        cls.fake_thread.join()

    def setUp(self):
        FakeUpstreamHandler.records.clear()
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name) / "web"
        root.mkdir()
        (root / "index.html").write_text("<html>index</html>", encoding="utf-8")
        (root / "main.dart.js").write_text("javascript", encoding="utf-8")
        (root / "app.wasm").write_bytes(b"wasm")
        (root / "canvaskit").mkdir()
        (root / "canvaskit/canvaskit.wasm").write_bytes(b"ck")
        (root / "assets").mkdir()
        (root / "assets/x.png").write_bytes(b"png")
        self.root = root
        self.clock_value = [100.0]
        upstream = "http://127.0.0.1:%d" % self.fake.server_port
        self.server = make_server(str(root), "127.0.0.1", 0, upstream, clock=lambda: self.clock_value[0])
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temp.cleanup()

    def request(self, path, method="GET", server=None):
        server = server or self.server
        conn = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=3)
        conn.request(method, path)
        response = conn.getresponse()
        body = response.read()
        result = response.status, dict(response.getheaders()), body
        conn.close()
        return result

    def test_A1_sitting_calendar_year_proxy(self):
        server = make_server(str(self.root), "127.0.0.1", 0, "http://127.0.0.1:1",
                             ourcommons_upstream="http://127.0.0.1:%d" % self.fake.server_port)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            status, headers, body = self.request("/ourcommons/sitting-calendar/2026", server=server)
            self.assertEqual((status, body), (200, b"<td class='2026-10-19 chamber-meeting'>"))
            self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
            self.request("/ourcommons/sitting-calendar/2026", server=server)
            status, headers, body = self.request("/ourcommons/sitting-calendar/2026", "HEAD", server=server)
            self.assertEqual((status, body), (200, b""))
            self.assertEqual([r[0] for r in FakeUpstreamHandler.records], ["/en/sitting-calendar/2026"])
        finally:
            server.shutdown()
            server.server_close()
            thread.join()

    def test_A2_sitting_calendar_disallowed_paths(self):
        for path in ("/ourcommons/sitting-calendar/20261", "/ourcommons/sitting-calendar/2026?x=1", "/ourcommons/en/other"):
            status, _headers, body = self.request(path)
            self.assertEqual(status, 404)
            self.assertEqual(json.loads(body), {"error": "not allowed"})
        self.assertEqual(FakeUpstreamHandler.records, [])

    def test_healthz(self):
        status, headers, body = self.request("/healthz")
        self.assertEqual((status, body), (200, b"ok"))
        self.assertEqual(headers["Content-Type"], "text/plain")

    def test_listing_is_proxied_with_headers_and_content(self):
        status, headers, body = self.request("/parlvu" + LISTING)
        self.assertEqual(status, 200)
        self.assertEqual(body, b'{"Weeks": []}')
        self.assertEqual(headers["Content-Type"], "application/json; charset=utf-8")
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(len(FakeUpstreamHandler.records), 1)
        path, method, upstream_headers = FakeUpstreamHandler.records[0]
        self.assertEqual((path, method), (LISTING, "GET"))
        self.assertEqual(upstream_headers["User-Agent"], "ParTake/0.1 (+https://github.com/noamvb/ParTake; personal, non-commercial)")

    def test_event_page_is_proxied(self):
        status, _headers, body = self.request("/parlvu" + EVENT)
        self.assertEqual((status, body), (200, b"<html>event</html>"))

    def test_upcoming_events_are_proxied(self):
        status, _headers, body = self.request("/parlvu" + UPCOMING)
        self.assertEqual((status, body), (200, b'{"ContentEntityDatas": []}'))
        self.assertEqual(FakeUpstreamHandler.records[0][0], UPCOMING)

    def test_allowed_proxy_paths(self):
        cases = [
            (LISTING, True),
            (EVENT, True),
            ("/Harmony/en/api/Data/GetUpcomingEvents?lastModified=", True),
            ("/Harmony/en/api/Data/GetUpcomingEvents?lastModified=20260924161128080", True),
            ("/Harmony/en/api/Data/GetUpcomingEvents", False),
            ("/Harmony/en/api/Data/GetUpcomingEvents?lastModified=abc", False),
            ("/Harmony/en/api/Data/GetUpcomingEvents?lastModified=2026092416112808", False),
            ("/Harmony/en/api/Data/GetUpcomingEvents?lastModified=&x=1", False),
            ("/Harmony/en/api/Data/GetUpcomingEvents?lastModified=&lastModified=", False),
            ("/Harmony/en/api/Data/GetCategoryList", False),
            (EVENT + "?x=1", False),
            ("/Harmony/en/PowerBrowser/PowerBrowserV2/-1/-1/abc", False),
            ("/Harmony/en/api/Data/GetListViewData?fromDate=2026092", False),
            ("/Harmony/en/api/Data/GetListViewData?evil=1", False),
            ("/Harmony/en/api/Data/GetListViewData/../../x", False),
            ("//evil.example/x", False),
        ]
        for path, expected in cases:
            with self.subTest(path=path):
                self.assertEqual(allowed_proxy_path(path), expected)

    def test_refused_proxy_path_is_not_forwarded(self):
        status, _headers, body = self.request("/parlvu/Harmony/en/api/Data/GetCategoryList")
        self.assertEqual((status, json.loads(body)), (404, {"error": "not allowed"}))
        self.assertEqual(len(FakeUpstreamHandler.records), 0)

    def test_post_is_rejected_without_upstream_request(self):
        status, _headers, _body = self.request("/parlvu" + EVENT, "POST")
        self.assertEqual(status, 405)
        self.assertEqual(FakeUpstreamHandler.records, [])

    def test_redirect_means_no_such_event_and_is_not_followed(self):
        status, _headers, body = self.request("/parlvu/Harmony/en/PowerBrowser/PowerBrowserV2/-1/-1/99999999")
        self.assertEqual((status, json.loads(body)), (404, {"error": "no such event"}))
        self.assertEqual(len(FakeUpstreamHandler.records), 1)

    def test_upstream_errors_become_502(self):
        status, _headers, body = self.request("/parlvu/Harmony/en/PowerBrowser/PowerBrowserV2/-1/-1/500")
        self.assertEqual((status, json.loads(body)), (502, {"error": "upstream 503"}))
        closed = ThreadingHTTPServer(("127.0.0.1", 0), FakeUpstreamHandler)
        port = closed.server_port
        closed.server_close()
        unreachable = make_server(str(self.root), "127.0.0.1", 0, "http://127.0.0.1:%d" % port)
        thread = threading.Thread(target=unreachable.serve_forever, daemon=True)
        thread.start()
        try:
            status, _headers, body = self.request("/parlvu" + EVENT, server=unreachable)
            self.assertEqual((status, json.loads(body)), (502, {"error": "upstream unreachable"}))
        finally:
            unreachable.shutdown()
            unreachable.server_close()
            thread.join()

    def test_proxy_cache_expires_after_thirty_seconds(self):
        self.request("/parlvu" + LISTING)
        self.request("/parlvu" + LISTING)
        self.assertEqual(len(FakeUpstreamHandler.records), 1)
        self.clock_value[0] += 31
        self.request("/parlvu" + LISTING)
        self.assertEqual(len(FakeUpstreamHandler.records), 2)

    def test_static_files_and_mime_types(self):
        status, headers, body = self.request("/")
        self.assertEqual((status, body), (200, b"<html>index</html>"))
        self.assertEqual(headers["Cache-Control"], "no-cache")
        status, headers, _body = self.request("/main.dart.js")
        self.assertEqual((status, headers["Content-Type"]), (200, "application/javascript"))
        self.assertEqual(headers["Cache-Control"], "no-cache")
        status, headers, _body = self.request("/canvaskit/canvaskit.wasm")
        self.assertEqual((status, headers["Cache-Control"]), (200, "public, max-age=86400"))
        status, headers, body = self.request("/app.wasm")
        self.assertEqual((status, headers["Content-Type"], body), (200, "application/wasm", b"wasm"))

    def test_spa_fallback_and_missing_asset(self):
        status, _headers, body = self.request("/player/45806")
        self.assertEqual((status, body), (200, b"<html>index</html>"))
        self.assertEqual(self.request("/missing.js")[0], 404)

    def test_traversal_paths_do_not_expose_outside_file(self):
        sentinel = Path(self.temp.name) / "secret.txt"
        sentinel.write_text("outside-secret-marker", encoding="utf-8")
        (self.root / "outside-link").symlink_to(sentinel)
        for path in ("/../server/partake_server.py", "/%2e%2e/%2e%2e/etc/passwd", "/assets/../../x", "/outside-link"):
            status, _headers, body = self.request(path)
            self.assertEqual(status, 404, path)
            self.assertNotIn(b"outside-secret-marker", body)

    def test_responses_include_nosniff(self):
        for path in ("/healthz", "/", "/missing.js", "/parlvu" + EVENT):
            _status, headers, _body = self.request(path)
            self.assertEqual(headers["X-Content-Type-Options"], "nosniff", path)


class CacheTests(unittest.TestCase):
    def test_slow_fetch_holds_up_only_its_own_key(self):
        cache = _Cache(lambda: 0.0)
        cache.get_or_fetch("hit", lambda: (200, {}, b"hit"))
        release, started = threading.Event(), threading.Event()
        calls, results = [], []

        def slow():
            calls.append(1)
            started.set()
            release.wait(5)
            return 200, {}, b"slow"

        def run(key, fetch):
            results.append((key, cache.get_or_fetch(key, fetch)[2]))

        threads = [threading.Thread(target=run, args=("slow", slow), daemon=True) for _ in range(2)]
        for thread in threads:
            thread.start()
        self.assertTrue(started.wait(5))
        others = [threading.Thread(target=run, args=("hit", slow), daemon=True),
                  threading.Thread(target=run, args=("new", lambda: (200, {}, b"new")), daemon=True)]
        for thread in others:
            thread.start()
        for thread in others:
            thread.join(2)
        try:
            self.assertEqual(sorted(results), [("hit", b"hit"), ("new", b"new")])
        finally:
            release.set()
            for thread in threads + others:
                thread.join(5)
        self.assertEqual(len(calls), 1)
        self.assertEqual(cache.fetching, {})


class FakeWatchHandler(BaseHTTPRequestHandler):
    records = []

    def handle_watch(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        type(self).records.append((self.command, self.path, body, dict(self.headers)))
        response = b'{ "version": 7, "follows": [] }'
        self.send_response(409 if self.command == "PUT" else 200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(response)

    do_GET = do_HEAD = do_PUT = do_POST = do_DELETE = handle_watch

    def log_message(self, *_args):
        pass


class WatchProxyTests(unittest.TestCase):
    def setUp(self):
        FakeWatchHandler.records.clear()
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "index.html").write_text("index")
        self.fake = ThreadingHTTPServer(("127.0.0.1", 0), FakeWatchHandler)
        self.run_server(self.fake)
        self.watch_url = "http://127.0.0.1:%d" % self.fake.server_port
        self.server = self.build(self.watch_url)

    def run_server(self, server):
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        def close():
            server.shutdown()
            server.server_close()
            thread.join()
        self.addCleanup(close)

    def build(self, watch_url):
        server = make_server(str(self.root), "127.0.0.1", 0, "http://127.0.0.1:1", watch_upstream=watch_url)
        self.run_server(server)
        return server

    def request(self, path, method="GET", body=None, headers=None, server=None):
        conn = http.client.HTTPConnection("127.0.0.1", (server or self.server).server_port, timeout=3)
        conn.request(method, path, body, headers or {})
        response = conn.getresponse()
        result = response.status, dict(response.getheaders()), response.read()
        conn.close()
        return result

    def test_19_watch_get(self):
        status, headers, body = self.request("/watch/api/follows?x=1")
        self.assertEqual((status, body), (200, b'{ "version": 7, "follows": [] }'))
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(headers["Content-Type"], "application/json")
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(FakeWatchHandler.records[0][:3], ("GET", "/api/follows?x=1", b""))
        self.request("/watch/api/follows?x=1")
        self.assertEqual(len(FakeWatchHandler.records), 2)
        for method in ("HEAD", "POST", "DELETE"):
            status, _headers, body = self.request("/watch/api/follows", method)
            self.assertEqual(status, 200)
            self.assertEqual(body, b"" if method == "HEAD" else b'{ "version": 7, "follows": [] }')
            self.assertEqual(FakeWatchHandler.records[-1][:2], (method, "/api/follows"))

    def test_20_watch_put_verbatim(self):
        sent = b'{ "version": 0, "follows": [] }'
        status, _headers, body = self.request("/watch/api/follows", "PUT", sent,
                                             {"Content-Type": "application/json", "Authorization": "Bearer t0k",
                                              "X-Do-Not-Forward": "private"})
        self.assertEqual((status, body), (409, b'{ "version": 7, "follows": [] }'))
        method, path, received, headers = FakeWatchHandler.records[0]
        self.assertEqual((method, path, received), ("PUT", "/api/follows", sent))
        self.assertEqual(headers["Authorization"], "Bearer t0k")
        self.assertEqual(headers["Content-Type"], "application/json")
        self.assertNotIn("X-Do-Not-Forward", headers)
        count = len(FakeWatchHandler.records)
        # Announce an oversize body without sending it: the server must refuse on
        # Content-Length alone (sending 1 MiB races its early reply into a reset).
        conn = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=3)
        conn.putrequest("PUT", "/watch/api/follows")
        conn.putheader("Content-Length", str(1024 * 1024 + 1))
        conn.endheaders()
        self.assertEqual(conn.getresponse().status, 413)
        conn.close()
        self.assertEqual(len(FakeWatchHandler.records), count)

    def test_21_watch_unsafe_paths(self):
        for path in ("/watch/api/../x", "/watch/api/a/%2e%2e/x", "/watch/api/a%2Fb", "/watch/api//x"):
            status, _headers, body = self.request(path)
            self.assertEqual((status, json.loads(body)), (404, {"error": "not allowed"}))
        self.assertEqual(FakeWatchHandler.records, [])

    def test_22_watch_unreachable(self):
        closed = ThreadingHTTPServer(("127.0.0.1", 0), FakeWatchHandler)
        port = closed.server_port
        closed.server_close()
        server = self.build("http://127.0.0.1:%d" % port)
        status, _headers, body = self.request("/watch/api/follows", server=server)
        self.assertEqual((status, json.loads(body)), (502, {"error": "watch unreachable"}))

    def test_23_watch_not_configured(self):
        server = make_server(str(self.root), "127.0.0.1", 0, "http://127.0.0.1:1")
        self.run_server(server)
        status, _headers, body = self.request("/watch/api/follows", server=server)
        self.assertEqual((status, json.loads(body)), (404, {"error": "watch not configured"}))
        self.assertEqual(self.request("/parlvu" + EVENT, "POST", server=server)[0], 405)


if __name__ == "__main__":
    unittest.main()
