"""Checks for asc.py against a pretend App Store Connect: `python3 -I .github/testflight/test_asc.py`."""
from __future__ import annotations

import base64
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import types
import unittest
import urllib.parse
from unittest import mock

spec = importlib.util.spec_from_file_location("asc", pathlib.Path(__file__).with_name("asc.py"))
asc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(asc)

APP = {"type": "apps", "id": "app1", "attributes": {"bundleId": "com.example.app", "name": "Example"}}
EXTERNAL = {"type": "betaGroups", "id": "g-ext", "attributes": {"name": "External", "isInternalGroup": False}}
INTERNAL = {"type": "betaGroups", "id": "g-int", "attributes": {"name": "Team", "isInternalGroup": True}}


def unpad(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def der_integer(number: bytes) -> bytes:
    number = number.lstrip(b"\x00") or b"\x00"
    if number[0] & 0x80:
        number = b"\x00" + number
    return b"\x02" + bytes([len(number)]) + number


class Pretend:
    """A transport, a clock and a sleep; `routes` maps (method, path) to a function of (query, body)."""

    def __init__(self):
        self.calls, self.routes, self.now = [], {}, 1_700_000_000.0

    def clock(self) -> float:
        return self.now

    def sleep(self, seconds: float) -> None:
        self.now += seconds

    def transport(self, method, url, headers, body):
        assert headers["Authorization"].startswith("Bearer ")
        parts = urllib.parse.urlsplit(url)
        query = dict(urllib.parse.parse_qsl(parts.query))
        payload = json.loads(body) if body else None
        self.calls.append((method, parts.path, query, payload))
        route = self.routes.get((method, parts.path))
        if route is None:
            return 404, json.dumps({"errors": [{"code": "NOT_FOUND", "detail": parts.path}]}).encode()
        status, document = route(query, payload)
        return status, json.dumps(document).encode() if document is not None else b""

    def sent(self, method: str) -> list:
        return [call for call in self.calls if call[0] == method]


def error(status: int, code: str, detail: str):
    return lambda query, body: (status, {"errors": [{"status": str(status), "code": code, "detail": detail}]})


def data(value):
    return lambda query, body: (200, {"data": value})


class WithKey(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.TemporaryDirectory()
        cls.key = os.path.join(cls.folder.name, "AuthKey_TEST.p8")
        made = subprocess.run(
            f'"{asc.openssl()}" ecparam -name prime256v1 -genkey -noout | "{asc.openssl()}" pkcs8 -topk8 -nocrypt -out "{cls.key}"',
            shell=True, capture_output=True)
        if made.returncode != 0 or not os.path.exists(cls.key):
            raise unittest.SkipTest("openssl cannot make a P-256 key here")

    @classmethod
    def tearDownClass(cls):
        cls.folder.cleanup()

    def client(self, pretend: Pretend):
        return asc.Client("KEYID12345", "issuer-uuid", self.key, transport=pretend.transport, clock=pretend.clock, sleep=pretend.sleep)

    def app_with_groups(self, pretend: Pretend, groups=(EXTERNAL, INTERNAL)):
        pretend.routes[("GET", "/v1/apps")] = data([APP])
        pretend.routes[("GET", "/v1/betaGroups")] = data(list(groups))

    def arguments(self, **changes):
        values = dict(bundle_id="com.example.app", group="External", marketing_version="9.0.0", build=101,
                      notes_file=None, commit="0123456789abcdef", timeout_minutes=40, appear_minutes=20, poll_seconds=30)
        values.update(changes)
        return types.SimpleNamespace(**values)


class KeyTests(WithKey):
    def test_token_is_an_es256_jwt_the_public_key_verifies(self):
        token = asc.make_token("KEYID12345", "issuer-uuid", self.key, 1_700_000_000)
        header, claims, signature = token.split(".")
        self.assertEqual(json.loads(unpad(header)), {"alg": "ES256", "kid": "KEYID12345", "typ": "JWT"})
        self.assertEqual(json.loads(unpad(claims)), {"iss": "issuer-uuid", "iat": 1_700_000_000, "exp": 1_700_000_900, "aud": "appstoreconnect-v1"})
        raw = unpad(signature)
        self.assertEqual(len(raw), 64)
        body = der_integer(raw[:32]) + der_integer(raw[32:])
        public = os.path.join(self.folder.name, "public.pem")
        subprocess.run([asc.openssl(), "pkey", "-in", self.key, "-pubout", "-out", public], check=True, capture_output=True)
        proof = os.path.join(self.folder.name, "signature.der")
        pathlib.Path(proof).write_bytes(b"\x30" + bytes([len(body)]) + body)
        checked = subprocess.run([asc.openssl(), "dgst", "-sha256", "-verify", public, "-signature", proof],
                                 input=f"{header}.{claims}".encode(), capture_output=True)
        self.assertEqual(checked.returncode, 0, checked.stdout + checked.stderr)

    def test_short_signature_numbers_are_padded(self):
        raw = asc.der_to_raw(b"\x30\x08" + b"\x02\x01\x05" + b"\x02\x03\x00\x80\x01")
        self.assertEqual(raw, b"\x00" * 31 + b"\x05" + b"\x00" * 30 + b"\x80\x01")
        for bad in (b"", b"\x31\x00", b"\x30\x03\x02\x01", b"\x30\x06\x02\x01\x05\x04\x01\x05"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                asc.der_to_raw(bad)

    def test_a_pasted_key_is_read_whole_on_one_line_escaped_or_as_base64(self):
        pem = pathlib.Path(self.key).read_text()
        for name, pasted in (
            ("whole", pem),
            ("windows", pem.replace("\n", "\r\n")),
            ("one line", " ".join(pem.split("\n"))),
            ("escaped", pem.strip().replace("\n", "\\n")),
            ("base64", base64.b64encode(pem.encode()).decode()),
            ("wrapped base64", base64.encodebytes(pem.encode()).decode()),
        ):
            with self.subTest(name=name):
                self.assertEqual(asc.normalize_p8(pasted), pem)
        for bad in ("", "KEYID12345", "-----BEGIN PRIVATE KEY-----\n-----END PRIVATE KEY-----"):
            with self.subTest(bad=bad), self.assertRaises(asc.Failure):
                asc.normalize_p8(bad)

    def test_key_command_writes_an_owner_only_file_and_refuses_a_wrong_secret(self):
        out = os.path.join(self.folder.name, "private_keys", "AuthKey_OUT.p8")
        with mock.patch.dict(os.environ, {"APP_STORE_CONNECT_API_KEY_P8": pathlib.Path(self.key).read_text()}), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(asc.main(["key", "--out", out]), 0)
        self.assertEqual(os.stat(out).st_mode & 0o777, 0o600)
        self.assertEqual(pathlib.Path(out).read_text(), pathlib.Path(self.key).read_text())
        shown = io.StringIO()
        with mock.patch.dict(os.environ, {"APP_STORE_CONNECT_API_KEY_P8": "not a key"}), contextlib.redirect_stdout(shown):
            self.assertEqual(asc.main(["key", "--out", out]), 1)
        self.assertIn("::error title=TestFlight external::", shown.getvalue())
        self.assertNotIn("not a key", shown.getvalue())


class ClientTests(WithKey):
    def test_retries_a_busy_server_and_follows_pages(self):
        pretend = Pretend()
        answers = [(503, {}), (200, {"data": [1], "links": {"next": asc.BASE_URL + "/v1/apps?cursor=2"}}), (200, {"data": [2]})]
        pretend.routes[("GET", "/v1/apps")] = lambda query, body: answers.pop(0)
        self.assertEqual(self.client(pretend).get_all("/v1/apps", {"limit": 1}), [1, 2])
        self.assertEqual(pretend.calls[2][2], {"cursor": "2"})

    def test_a_refused_key_says_which_secrets_to_check(self):
        pretend = Pretend()
        pretend.routes[("GET", "/v1/apps")] = error(401, "NOT_AUTHORIZED", "Authentication credentials are missing or invalid.")
        with self.assertRaises(asc.Failure) as raised:
            self.client(pretend).get("/v1/apps")
        self.assertIn("APP_STORE_CONNECT_KEY_ID", str(raised.exception))
        self.assertEqual(len(pretend.calls), 2)

    def test_the_token_never_follows_a_link_to_another_host(self):
        pretend = Pretend()
        pretend.routes[("GET", "/v1/apps")] = lambda query, body: (200, {"data": [], "links": {"next": "https://example.com/v1/apps"}})
        with self.assertRaises(asc.Failure):
            self.client(pretend).get_all("/v1/apps")
        self.assertEqual(len(pretend.calls), 1)

    def test_a_new_token_after_ten_minutes(self):
        pretend = Pretend()
        client = self.client(pretend)
        first = client.bearer()
        self.assertEqual(client.bearer(), first)
        pretend.now += 601
        self.assertNotEqual(client.bearer(), first)


class GroupTests(WithKey):
    def test_only_an_external_group_of_that_exact_name(self):
        pretend = Pretend()
        self.app_with_groups(pretend)
        client = self.client(pretend)
        self.assertEqual(asc.find_external_group(client, "app1", "External")["id"], "g-ext")
        with self.assertRaises(asc.Failure) as internal:
            asc.find_external_group(client, "app1", "Team")
        self.assertIn("internal", str(internal.exception))
        with self.assertRaises(asc.Failure) as missing:
            asc.find_external_group(client, "app1", "external")
        self.assertIn("TESTFLIGHT_EXTERNAL_GROUP", str(missing.exception))
        self.assertNotIn("Team", str(missing.exception))

    def test_an_app_this_key_cannot_see(self):
        pretend = Pretend()
        pretend.routes[("GET", "/v1/apps")] = data([{"type": "apps", "id": "x", "attributes": {"bundleId": "com.example.app.other"}}])
        with self.assertRaises(asc.Failure) as raised:
            asc.find_app(self.client(pretend), "com.example.app")
        self.assertIn("IOS_BUNDLE_ID", str(raised.exception))


class NumberAndNotesTests(unittest.TestCase):
    def test_build_number_passes_what_is_already_uploaded(self):
        self.assertEqual(asc.next_build_number(101, ()), 101)
        self.assertEqual(asc.next_build_number(101, (7,)), 101)
        self.assertEqual(asc.next_build_number(101, (101,)), 102)
        self.assertEqual(asc.next_build_number(101, (202612131200,)), 202612131201)
        self.assertEqual(asc.next_build_number(101, (300, 2)), 301)
        self.assertEqual(asc.version_key("1.2.3"), (1, 2, 3))
        self.assertEqual(asc.version_key("beta"), ())

    def test_what_to_test_is_the_message_without_trailers_and_within_the_limit(self):
        message = "feat(ios): a thing\n\nMore about it.\n\nCo-Authored-By: Someone <someone@example.com>\nClaude-Session: https://example.com/x\n"
        self.assertEqual(asc.what_to_test(message, "0123456789abcdef"), "feat(ios): a thing\n\nMore about it.\n\nCommit 0123456.")
        self.assertNotIn("@", asc.what_to_test(message))
        long = asc.what_to_test("x" * 9000, "0123456789abcdef")
        self.assertEqual(len(long), asc.WHAT_TO_TEST_LIMIT)
        self.assertTrue(long.endswith("…\n\nCommit 0123456."))
        self.assertEqual(asc.what_to_test("  \n", "0123456789abcdef"), "Commit 0123456.")
        self.assertEqual(asc.what_to_test(""), "A new build.")

    def test_what_to_test_command_reads_a_message_and_no_key(self):
        message = "fix(ios): el teclado ya no se cierra — ñ\n\nSigned-off-by: Someone <someone@example.com>\n"
        environment = {name: value for name, value in os.environ.items() if not name.startswith(("ASC_", "APP_STORE_CONNECT_"))}
        run = subprocess.run(
            [sys.executable, "-I", asc.__file__, "what-to-test", "--commit", "0123456789abcdef"],
            input=message.encode("utf-8"), capture_output=True, check=True, env={**environment, "LC_ALL": "C"},
        )
        self.assertEqual(run.stdout.decode("utf-8"), "fix(ios): el teclado ya no se cierra — ñ\n\nCommit 0123456.\n")


class PreflightTests(WithKey):
    def run_preflight(self, pretend: Pretend, **changes):
        with tempfile.NamedTemporaryFile("r+") as output, mock.patch.dict(os.environ, {"GITHUB_OUTPUT": output.name}):
            shown = io.StringIO()
            with contextlib.redirect_stdout(shown):
                number = asc.preflight(self.arguments(**changes), self.client(pretend))
            return number, output.read(), shown.getvalue()

    def test_gives_the_build_number_and_warns_about_missing_review_information(self):
        pretend = Pretend()
        self.app_with_groups(pretend)
        pretend.routes[("GET", "/v1/builds")] = data([{"id": "b0", "attributes": {"version": "140"}}, {"id": "b1", "attributes": {"version": "9"}}])
        pretend.routes[("GET", "/v1/apps/app1/betaAppReviewDetail")] = data({"attributes": {"contactFirstName": "A", "contactEmail": "private@example.com"}})
        pretend.routes[("GET", "/v1/apps/app1/betaAppLocalizations")] = data([{"attributes": {"description": "What it is"}}])
        number, output, shown = self.run_preflight(pretend)
        self.assertEqual(number, 141)
        self.assertEqual(output, "build-number=141\n")
        self.assertIn("::warning", shown)
        self.assertIn("contact phone", shown)
        self.assertIn("Feedback Email", shown)
        self.assertNotIn("private@example.com", shown)
        self.assertEqual(pretend.sent("POST") + pretend.sent("PATCH") + pretend.sent("DELETE"), [])

    def test_an_internal_group_stops_it_before_any_build(self):
        pretend = Pretend()
        self.app_with_groups(pretend)
        with self.assertRaises(asc.Failure):
            self.run_preflight(pretend, group="Team")
        self.assertNotIn(("GET", "/v1/builds"), [call[:2] for call in pretend.calls])


class DistributeTests(WithKey):
    def stage(self, states=("PROCESSING", "VALID"), external=("PROCESSING", "READY_FOR_BETA_SUBMISSION", "WAITING_FOR_BETA_REVIEW"), in_review=()):
        pretend = Pretend()
        self.app_with_groups(pretend)
        states, external = list(states), list(external)

        def builds(query, body):
            if "filter[betaAppReviewSubmission.betaReviewState]" in query:
                return 200, {"data": [{"id": other, "attributes": {"version": "100"}} for other in in_review]}
            self.assertEqual((query["filter[app]"], query["filter[version]"], query["filter[preReleaseVersion.version]"]), ("app1", "101", "9.0.0"))
            if not states:
                return 200, {"data": []}
            state = states.pop(0) if len(states) > 1 else states[0]
            return 200, {"data": [{"type": "builds", "id": "b101", "attributes": {"version": "101", "processingState": state}}]}

        def detail(query, body):
            state = external.pop(0) if len(external) > 1 else external[0]
            return 200, {"data": {"attributes": {"externalBuildState": state}}}

        pretend.routes[("GET", "/v1/builds")] = builds
        pretend.routes[("GET", "/v1/builds/b101/buildBetaDetail")] = detail
        pretend.routes[("GET", "/v1/builds/b101/betaBuildLocalizations")] = data([{"id": "loc-es", "attributes": {"locale": "es-ES"}}])
        pretend.routes[("PATCH", "/v1/betaBuildLocalizations/loc-es")] = lambda query, body: (200, {"data": {}})
        pretend.routes[("POST", "/v1/betaAppReviewSubmissions")] = lambda query, body: (201, {"data": {}})
        pretend.routes[("POST", "/v1/betaGroups/g-ext/relationships/builds")] = lambda query, body: (204, None)
        return pretend

    def run_distribute(self, pretend: Pretend, **changes):
        with tempfile.TemporaryDirectory() as folder:
            notes, summary = os.path.join(folder, "notes.txt"), os.path.join(folder, "summary.md")
            pathlib.Path(notes).write_text("fix(ios): the thing\n\nCo-authored-by: A <a@example.com>\n")
            shown = io.StringIO()
            with mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": summary}), contextlib.redirect_stdout(shown):
                asc.distribute(self.arguments(notes_file=notes, **changes), self.client(pretend))
            return shown.getvalue(), pathlib.Path(summary).read_text()

    def test_waits_sets_the_notes_submits_and_adds_to_the_external_group(self):
        pretend = self.stage()
        shown, summary = self.run_distribute(pretend)
        changes = [call for call in pretend.calls if call[0] != "GET"]
        self.assertEqual([call[:2] for call in changes], [
            ("PATCH", "/v1/betaBuildLocalizations/loc-es"),
            ("POST", "/v1/betaAppReviewSubmissions"),
            ("POST", "/v1/betaGroups/g-ext/relationships/builds"),
        ])
        self.assertEqual(changes[0][3]["data"]["attributes"], {"whatsNew": "fix(ios): the thing\n\nCommit 0123456."})
        self.assertEqual(changes[1][3]["data"]["relationships"]["build"]["data"], {"type": "builds", "id": "b101"})
        self.assertEqual(changes[2][3], {"data": [{"type": "builds", "id": "b101"}]})
        self.assertIn("submitted for Beta App Review", summary)
        self.assertIn("`WAITING_FOR_BETA_REVIEW`", summary)
        self.assertNotIn("::warning", shown)

    def test_a_build_with_no_localization_gets_an_english_one(self):
        pretend = self.stage()
        pretend.routes[("GET", "/v1/builds/b101/betaBuildLocalizations")] = data([])
        pretend.routes[("POST", "/v1/betaBuildLocalizations")] = lambda query, body: (201, {"data": {}})
        self.run_distribute(pretend)
        created = [call for call in pretend.sent("POST") if call[1] == "/v1/betaBuildLocalizations"][0][3]["data"]
        self.assertEqual(created["attributes"]["locale"], "en-US")
        self.assertEqual(created["relationships"]["build"]["data"]["id"], "b101")

    def test_an_approved_version_needs_no_second_submission(self):
        pretend = self.stage(external=("BETA_APPROVED",))
        _, summary = self.run_distribute(pretend)
        self.assertNotIn("/v1/betaAppReviewSubmissions", [call[1] for call in pretend.sent("POST")])
        self.assertIn("/v1/betaGroups/g-ext/relationships/builds", [call[1] for call in pretend.sent("POST")])
        self.assertIn("already past submission", summary)

    def test_another_build_in_review_is_a_warning_and_the_build_still_joins_the_group(self):
        for name, pretend in (("seen first", self.stage(in_review=("b100",))), ("refused", self.stage())):
            with self.subTest(name=name):
                if name == "refused":
                    pretend.routes[("POST", "/v1/betaAppReviewSubmissions")] = error(422, "ENTITY_UNPROCESSABLE.ANOTHER_BUILD_IN_REVIEW", "Another build is in review.")
                shown, summary = self.run_distribute(pretend)
                self.assertIn("::warning", shown)
                self.assertIn("waiting", summary)
                self.assertIn("/v1/betaGroups/g-ext/relationships/builds", [call[1] for call in pretend.sent("POST")])

    def test_missing_review_information_fails_and_names_where_to_fill_it_in(self):
        pretend = self.stage()
        pretend.routes[("POST", "/v1/betaAppReviewSubmissions")] = error(422, "ENTITY_UNPROCESSABLE", "Beta App Description is required.")
        with self.assertRaises(asc.Failure) as raised:
            self.run_distribute(pretend)
        self.assertIn("Beta App Description is required.", str(raised.exception))
        self.assertIn("Test Information", str(raised.exception))
        self.assertNotIn("/v1/betaGroups/g-ext/relationships/builds", [call[1] for call in pretend.sent("POST")])

    def test_a_build_apple_refuses_fails_and_changes_nothing(self):
        for state in ("INVALID", "FAILED"):
            with self.subTest(state=state):
                pretend = self.stage(states=("PROCESSING", state))
                with self.assertRaises(asc.Failure):
                    self.run_distribute(pretend)
                self.assertEqual([call for call in pretend.calls if call[0] != "GET"], [])

    def test_an_upload_that_never_shows_up_fails_after_the_wait(self):
        pretend = self.stage(states=())
        with self.assertRaises(asc.Failure) as raised:
            self.run_distribute(pretend)
        self.assertIn("did not show up", str(raised.exception))
        self.assertGreater(pretend.now - 1_700_000_000.0, 20 * 60)
        self.assertLess(pretend.now - 1_700_000_000.0, 22 * 60)

    def test_processing_that_never_ends_fails_after_the_timeout(self):
        pretend = self.stage(states=("PROCESSING",))
        with self.assertRaises(asc.Failure) as raised:
            self.run_distribute(pretend)
        self.assertIn("still processing", str(raised.exception))
        self.assertLess(pretend.now - 1_700_000_000.0, 42 * 60)

    def test_an_internal_group_is_refused_before_anything_is_changed(self):
        pretend = self.stage()
        with self.assertRaises(asc.Failure):
            self.run_distribute(pretend, group="Team")
        self.assertEqual([call for call in pretend.calls if call[0] != "GET"], [])
        with self.assertRaises(asc.Failure):
            asc.add_to_group(self.client(pretend), INTERNAL, "b101")
        self.assertEqual(pretend.sent("POST"), [])

    def test_export_compliance_still_open_fails_with_what_to_do(self):
        pretend = self.stage(external=("MISSING_EXPORT_COMPLIANCE",))
        with self.assertRaises(asc.Failure) as raised:
            self.run_distribute(pretend)
        self.assertIn("export compliance", str(raised.exception))
        self.assertEqual(pretend.sent("POST"), [])


class CertificateTests(WithKey):
    def test_revokes_only_development_certificates_whose_serial_is_on_this_runner(self):
        pretend = Pretend()
        pretend.routes[("GET", "/v1/certificates")] = data([
            {"id": "made-here", "attributes": {"serialNumber": "0A1B2C", "certificateType": "DEVELOPMENT"}},
            {"id": "someone-elses", "attributes": {"serialNumber": "FFFF01", "certificateType": "DEVELOPMENT"}},
            {"id": "distribution", "attributes": {"serialNumber": "0A1B2C", "certificateType": "DISTRIBUTION"}},
        ])
        pretend.routes[("DELETE", "/v1/certificates/made-here")] = lambda query, body: (204, None)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(asc.revoke_runner_certificates(None, self.client(pretend), serials={"A1B2C"}), 1)
        self.assertEqual([call[1] for call in pretend.sent("DELETE")], ["/v1/certificates/made-here"])

    def test_reads_the_serials_of_development_certificates_in_the_keychain_only(self):
        def certificate(name: str) -> tuple:
            made = subprocess.run(
                [asc.openssl(), "req", "-x509", "-new", "-key", self.key, "-subj", f"/CN={name}/O=Example", "-days", "1"],
                capture_output=True, text=True, check=True).stdout
            shown = subprocess.run([asc.openssl(), "x509", "-noout", "-serial"], input=made, capture_output=True, text=True, check=True).stdout
            return made, shown.strip().split("=")[1].upper().lstrip("0")

        try:
            development, serial = certificate("Apple Development: Created via API (KEYID12345)")
            distribution, _ = certificate("Apple Distribution: Example (TEAM123456)")
        except (subprocess.CalledProcessError, IndexError):
            self.skipTest("openssl cannot make a certificate here")
        real = subprocess.run

        def run(command, **options):
            if command[0] == "security":
                return types.SimpleNamespace(stdout=development + distribution, returncode=0)
            return real(command, **options)

        with mock.patch.object(asc.subprocess, "run", run):
            self.assertEqual(asc.runner_development_serials(), {serial})
        with mock.patch.object(asc.subprocess, "run", side_effect=FileNotFoundError("security")):
            self.assertEqual(asc.runner_development_serials(), set())

    def test_a_runner_with_no_development_certificate_asks_nothing(self):
        pretend = Pretend()
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(asc.revoke_runner_certificates(None, self.client(pretend), serials=set()), 0)
        self.assertEqual(pretend.calls, [])


class DistributionSigningTests(WithKey):
    def setUp(self):
        self.work = tempfile.TemporaryDirectory()
        self.addCleanup(self.work.cleanup)
        self.archive = os.path.join(self.work.name, "HEX.xcarchive")
        app = os.path.join(self.archive, "Products", "Applications", "Example.app")
        for folder, identifier in ((app, "com.example.app"), (os.path.join(app, "PlugIns", "Keyboard.appex"), "com.example.app.keyboard"),
                                   (os.path.join(app, "Frameworks", "Shared.framework"), "com.example.shared")):
            os.makedirs(folder)
            with open(os.path.join(folder, "Info.plist"), "wb") as file:
                plistlib.dump({"CFBundleIdentifier": identifier}, file)
        self.dir = os.path.join(self.work.name, "distribution")
        self.options = os.path.join(self.work.name, "ExportOptions.plist")

    def arguments(self, **changes):
        return types.SimpleNamespace(archive=self.archive, team="TEAM123456", dir=self.dir, export_options=self.options)

    def account(self, pretend: Pretend):
        pretend.routes[("GET", "/v1/bundleIds")] = data([
            {"id": "mac", "attributes": {"identifier": "com.example.app", "platform": "MAC_OS"}},
            {"id": "b-app", "attributes": {"identifier": "com.example.app", "platform": "IOS"}},
            {"id": "b-keyboard", "attributes": {"identifier": "com.example.app.keyboard", "platform": "UNIVERSAL"}},
            {"id": "b-other", "attributes": {"identifier": "com.example.app.other", "platform": "IOS"}},
        ])
        pretend.routes[("POST", "/v1/certificates")] = lambda query, body: (
            201, {"data": {"id": "cert1", "attributes": {"certificateContent": base64.b64encode(b"DER").decode()}}})
        pretend.routes[("POST", "/v1/profiles")] = lambda query, body: (201, {"data": {
            "id": "p-" + body["data"]["relationships"]["bundleId"]["data"]["id"],
            "attributes": {"uuid": "0000-" + body["data"]["relationships"]["bundleId"]["data"]["id"],
                           "profileContent": base64.b64encode(body["data"]["attributes"]["name"].encode()).decode()}}})

    def state(self) -> dict:
        with open(os.path.join(self.dir, "state.json"), encoding="utf-8") as file:
            return json.load(file)

    def make(self, pretend: Pretend):
        try:
            with contextlib.redirect_stdout(io.StringIO()), mock.patch.dict(os.environ, {"GITHUB_RUN_ID": "77", "GITHUB_RUN_ATTEMPT": "2"}):
                return asc.distribution_signing(self.arguments(), self.client(pretend))
        except asc.Failure as failure:
            if "openssl" in str(failure):
                self.skipTest("openssl cannot make an RSA key and a certificate request here")
            raise

    def test_a_certificate_and_a_profile_for_the_app_and_each_extension(self):
        pretend = Pretend()
        self.account(pretend)
        options = self.make(pretend)
        certificate = pretend.sent("POST")[0][3]["data"]["attributes"]
        self.assertEqual(certificate["certificateType"], "DISTRIBUTION")
        self.assertIn("BEGIN CERTIFICATE REQUEST", certificate["csrContent"])
        profiles = [call[3]["data"] for call in pretend.sent("POST")[1:]]
        self.assertEqual([p["relationships"]["bundleId"]["data"]["id"] for p in profiles], ["b-app", "b-keyboard"])
        self.assertTrue(all(p["attributes"]["profileType"] == "IOS_APP_STORE" for p in profiles))
        self.assertTrue(all(p["relationships"]["certificates"]["data"] == [{"type": "certificates", "id": "cert1"}] for p in profiles))
        self.assertEqual(self.state(), {"certificate": "cert1", "profiles": ["p-b-app", "p-b-keyboard"]})
        self.assertEqual(os.stat(os.path.join(self.dir, "distribution.key")).st_mode & 0o777, 0o600)
        with open(os.path.join(self.dir, "distribution.cer"), "rb") as file:
            self.assertEqual(file.read(), b"DER")
        with open(os.path.join(self.dir, "0000-b-keyboard.mobileprovision"), "rb") as file:
            self.assertEqual(file.read(), b"TestFlight workflow 77-2 com.example.app.keyboard")
        with open(self.options, "rb") as file:
            self.assertEqual(plistlib.load(file), options)
        self.assertEqual(options["provisioningProfiles"], {
            "com.example.app": "TestFlight workflow 77-2 com.example.app",
            "com.example.app.keyboard": "TestFlight workflow 77-2 com.example.app.keyboard"})
        self.assertEqual((options["signingStyle"], options["signingCertificate"], options["teamID"], options["method"]),
                         ("manual", "Apple Distribution", "TEAM123456", "app-store-connect"))
        self.assertIs(options["testFlightInternalTestingOnly"], False)

    def test_an_app_id_the_team_lacks_stops_it_before_anything_is_made(self):
        pretend = Pretend()
        pretend.routes[("GET", "/v1/bundleIds")] = data([{"id": "b-app", "attributes": {"identifier": "com.example.app", "platform": "IOS"}}])
        with self.assertRaisesRegex(asc.Failure, "no App ID for com.example.app.keyboard"):
            self.make(pretend)
        self.assertEqual(pretend.sent("POST"), [])

    def test_a_refused_certificate_says_what_the_key_needs(self):
        pretend = Pretend()
        self.account(pretend)
        pretend.routes[("POST", "/v1/certificates")] = error(403, "FORBIDDEN_ERROR", "This request is forbidden for security reasons")
        with self.assertRaisesRegex(asc.Failure, "forbidden.*App Manager or Admin"):
            self.make(pretend)
        self.assertEqual(len(pretend.sent("POST")), 1)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(asc.remove_distribution_signing(self.arguments(), self.client(pretend)), 0)
        self.assertEqual(pretend.sent("DELETE"), [])

    def test_what_was_made_before_a_failure_is_still_removed(self):
        pretend = Pretend()
        self.account(pretend)
        made = pretend.routes[("POST", "/v1/profiles")]
        pretend.routes[("POST", "/v1/profiles")] = lambda query, body: (
            made(query, body) if body["data"]["relationships"]["bundleId"]["data"]["id"] == "b-app"
            else (409, {"errors": [{"code": "ENTITY_ERROR", "detail": "no such capability"}]}))
        with self.assertRaisesRegex(asc.Failure, "App Store profile for com.example.app.keyboard: .*no such capability"):
            self.make(pretend)
        pretend.routes[("DELETE", "/v1/profiles/p-b-app")] = error(404, "NOT_FOUND", "gone")
        pretend.routes[("DELETE", "/v1/certificates/cert1")] = lambda query, body: (204, None)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(asc.remove_distribution_signing(self.arguments(), self.client(pretend)), 0)
        self.assertEqual([call[1] for call in pretend.sent("DELETE")], ["/v1/profiles/p-b-app", "/v1/certificates/cert1"])

    def test_a_certificate_that_cannot_be_revoked_is_a_warning(self):
        pretend = Pretend()
        os.makedirs(self.dir)
        with open(os.path.join(self.dir, "state.json"), "w", encoding="utf-8") as file:
            json.dump({"certificate": "cert1", "profiles": []}, file)
        pretend.routes[("DELETE", "/v1/certificates/cert1")] = error(403, "FORBIDDEN_ERROR", "not this key")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(asc.remove_distribution_signing(self.arguments(), self.client(pretend)), 1)
        self.assertIn("::warning title=TestFlight external::Could not remove this run's certificate", out.getvalue())

    def test_a_run_that_made_nothing_asks_nothing(self):
        pretend = Pretend()
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(asc.remove_distribution_signing(self.arguments(), self.client(pretend)), 0)
        self.assertEqual(pretend.calls, [])


if __name__ == "__main__":
    unittest.main()
