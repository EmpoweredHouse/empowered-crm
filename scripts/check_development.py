#!/usr/bin/env python3
"""Exercise real dev boot and HTTP authentication. Run after mix setup, with ports 4100/4101 free."""
from http.cookiejar import CookieJar
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import build_opener, HTTPCookieProcessor, HTTPRedirectHandler, Request

ROOT = Path(__file__).resolve().parents[1]
BASE = "http://localhost:4100"


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Inputs(HTMLParser):
    def __init__(self, body):
        super().__init__()
        self.values = {}
        self.feed(body)

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "input" and "name" in attrs:
            self.values[attrs["name"]] = attrs.get("value", "")


def request(client, path, data=None, headers=None):
    req = Request(BASE + path, data=data, headers=headers or {})
    try:
        response = client.open(req, timeout=10)
    except HTTPError as error:
        response = error
    with response:
        return response.code, response.headers, response.read().decode()


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def exercise(token):
    browser = build_opener(HTTPCookieProcessor(CookieJar()), NoRedirect())
    browser.addheaders = [("Accept", "text/html")]
    anonymous = build_opener(NoRedirect())
    check(request(anonymous, "/dev/sign-in")[0] == 403, "Missing startup token was not refused")
    status, headers, _ = request(browser, "/auth/ehos/sign-in?return_to=/companies")
    check(status == 302 and headers["Location"].startswith("/dev/sign-in"), "Sign-in link did not reach dev mode")
    status, response_headers, _ = request(browser, "/dev/sign-in?" + urlencode({"token": token, "return_to": "/companies"}))
    check(status == 303, "Startup token did not redirect to a clean sign-in address")
    location = response_headers["Location"]
    check(location == "/dev/sign-in?return_to=%2Fcompanies", "Redirect did not preserve the destination without the token")
    status, _, body = request(browser, location)
    check(status == 200, "Session did not open sign-in form after token removal")
    check(token not in body, "Sign-in page exposed the startup token")
    check('href="/assets/css/app.css"' in body, "Sign-in page did not link the application stylesheet")
    inputs = Inputs(body).values
    check(inputs.get("actors[]") == "crm.member", "CRM member is not offered")
    form = {"subject": "development-smoke", "actors[]": "crm.member", "return_to": "/companies"}
    headers = {"Content-Type": "application/x-www-form-urlencoded"}
    check(request(browser, "/dev/sign-in", urlencode(form).encode(), headers)[0] == 403, "Missing CSRF token was not refused")
    form["_csrf_token"] = inputs["_csrf_token"]
    status, response_headers, _ = request(browser, "/dev/sign-in", urlencode(form).encode(), headers)
    check(status == 303 and response_headers["Location"] == "/companies", f"Form did not sign in (HTTP {status})")
    status, _, body = request(browser, "/companies")
    check(status == 200 and "Companies" in body and "sign-out" in body, "Authenticated companies page did not render")
    check("phoenix/live_reload/frame" in body, "Live reload is not injected")
    for path in ("/assets/js/app.js", "/assets/css/app.css"):
        check(request(browser, path)[0] == 200, "Development resource unavailable: " + path)
    status, dashboard_headers, _ = request(browser, "/dev/dashboard")
    check(status == 302 and dashboard_headers["Location"].startswith("/dev/dashboard/"),
          "Development dashboard route was shadowed")
    check(request(browser, dashboard_headers["Location"])[0] == 200, "Dashboard did not render")
    # The API still requires a credential even when the browser has a local session.
    command = "/api/commands/crm.add_company"
    payload = json.dumps({"name": []}).encode()
    check(request(anonymous, command, payload, {"Content-Type": "application/json"})[0] == 401,
          "Anonymous API command was not refused")
    status, _, body = request(anonymous, "/dev/credential",
                              json.dumps({"subject": "development-smoke", "actors": ["crm.member"]}).encode(),
                              {"Content-Type": "application/json", "x-dev-sign-in-token": token})
    check(status == 200, "Could not issue a local API credential")
    credential = json.loads(body)["credential"]
    status, _, _ = request(anonymous, command, payload,
                           {"Content-Type": "application/json", "Authorization": "Bearer " + credential})
    check(status == 422, "Authenticated command did not reach input validation")
    status, _, _ = request(anonymous, "/api/queries/crm.list_companies",
                           headers={"Authorization": "Bearer " + credential})
    check(status == 200, "Credential could not query companies")
    # End the smoke session through the normal CSRF-protected sign-out route.
    _, _, body = request(browser, "/companies")
    csrf = Inputs(body).values["_csrf_token"]
    check(request(browser, "/auth/ehos/sign-out", urlencode({"_csrf_token": csrf}).encode(), headers)[0] == 302,
          "Sign-out did not complete")
    status, _, _ = request(browser, "/companies")
    check(status in (302, 303), f"Signed-out browser was not redirected (HTTP {status})")
    print("PASS: dev boot, token removal, stylesheet link, token/CSRF guards, sign-in/out, protected page, assets, live reload, API authentication")


def main():
    for port in (4100, 4101):
        with socket.socket() as probe:
            check(probe.connect_ex(("127.0.0.1", port)) != 0, f"Port {port} is occupied; stop the dev server first")
    env = dict(os.environ, MIX_ENV="dev")
    with tempfile.NamedTemporaryFile(mode="w+") as log:
        process = subprocess.Popen(["mise", "exec", "--", "mix", "phx.server"], cwd=ROOT, env=env,
                                   stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            deadline = time.monotonic() + 120
            token = None
            while time.monotonic() < deadline:
                check(process.poll() is None, "Development server failed to start; run mix phx.server for diagnostics")
                match = re.search(r"/dev/sign-in\?token=([A-Za-z0-9_-]+)", Path(log.name).read_text())
                if match:
                    token = match[1]
                    try:
                        if request(build_opener(NoRedirect()), "/")[0] == 200:
                            break
                    except (URLError, TimeoutError):
                        pass
                time.sleep(0.25)
            else:
                raise RuntimeError("Development server did not become ready within 120 seconds")
            exercise(token)
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()


if __name__ == "__main__":
    main()
