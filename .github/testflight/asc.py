#!/usr/bin/env python3
"""App Store Connect for the fork's TestFlight workflow (.github/workflows/testflight-external.yml).

Only the standard library and the system's openssl: nothing is installed in the job that
holds the API key. docs/testflight-fork.md is the guide.

    asc.py key --out <file>              the .p8 from APP_STORE_CONNECT_API_KEY_P8, checked
    asc.py preflight ...                 the app, the external group, the build number to use
    asc.py distribution-signing ...      a certificate and App Store profiles to sign this upload with
    asc.py distribute ...                processing, What to Test, Beta App Review, the group
    asc.py remove-distribution-signing   that certificate and those profiles, removed again
    asc.py revoke-runner-certificates    the development certificates this runner made
    asc.py what-to-test [--commit <sha>] What to Test for the commit message on standard input

`key` reads APP_STORE_CONNECT_API_KEY_P8. `what-to-test` reads no key: Xcode Cloud's build
of the fork (ios/ci_scripts/ci_post_xcodebuild.sh) writes its notes with it. The others
read ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (the .p8 file). A build is only ever given
to a group that App Store Connect says is external (`find_external_group`); no command
takes an internal one.
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import plistlib
import re
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE_URL = "https://api.appstoreconnect.apple.com"
WHAT_TO_TEST_LIMIT = 4000
# Trailers of a commit message that are no use to a tester (and may hold an address).
TRAILERS = re.compile(r"^(co-authored-by|signed-off-by|claude-session|reviewed-by):", re.IGNORECASE)
# States of a build that has already been sent to Beta App Review, or is past it.
SUBMITTED = {"WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING"}
DEVELOPMENT_CERTIFICATES = {"DEVELOPMENT", "IOS_DEVELOPMENT"}


class Failure(Exception):
    """Something the person setting this up has to see, in words they can act on."""


class ApiError(Exception):
    def __init__(self, status: int, errors: list, method: str, path: str):
        self.status = status
        self.errors = errors
        parts = [f"{e.get('code', '')}: {e.get('detail') or e.get('title') or ''}".strip(": ") for e in errors]
        self.text = "; ".join(p for p in parts if p) or f"HTTP {status}"
        super().__init__(f"App Store Connect answered {status} to {method} {path}: {self.text}")

    def mentions(self, pattern: str) -> bool:
        return bool(re.search(pattern, json.dumps(self.errors), re.IGNORECASE))


# ---- Workflow output -------------------------------------------------------------------


def escape(message: str) -> str:
    return message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def annotate(kind: str, message: str) -> None:
    print(f"::{kind} title=TestFlight external::{escape(message)}", flush=True)


def append(variable: str, text: str) -> None:
    path = os.environ.get(variable)
    if path:
        with open(path, "a", encoding="utf-8") as file:
            file.write(text)


def summarize(text: str) -> None:
    print(text, flush=True)
    append("GITHUB_STEP_SUMMARY", text + "\n")


# ---- The key and its tokens ------------------------------------------------------------


def openssl() -> str:
    # macOS's own (LibreSSL), not whichever Homebrew one is first on PATH.
    return os.environ.get("OPENSSL") or ("/usr/bin/openssl" if os.path.exists("/usr/bin/openssl") else "openssl")


def normalize_p8(raw: str) -> str:
    """The PEM as openssl and Xcode read it, from a secret pasted whole, on one line, with
    literal \\n, or as base64 of the file."""
    text = raw.strip().replace("\\n", "\n")
    if "BEGIN" not in text:
        try:
            text = base64.b64decode(re.sub(r"\s+", "", text), validate=True).decode("ascii").strip()
        except (ValueError, UnicodeDecodeError):
            text = ""
    match = re.search(r"-----BEGIN PRIVATE KEY-----(.*?)-----END PRIVATE KEY-----", text, re.DOTALL)
    body = re.sub(r"\s+", "", match.group(1)) if match else ""
    if not body or not re.fullmatch(r"[A-Za-z0-9+/=]+", body):
        raise Failure(
            "The APP_STORE_CONNECT_API_KEY_P8 secret is not a .p8 private key. Paste the whole AuthKey_….p8 "
            "file, with its BEGIN PRIVATE KEY and END PRIVATE KEY lines."
        )
    lines = [body[i : i + 64] for i in range(0, len(body), 64)]
    return "\n".join(["-----BEGIN PRIVATE KEY-----", *lines, "-----END PRIVATE KEY-----"]) + "\n"


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def der_to_raw(signature: bytes, size: int = 32) -> bytes:
    """An ECDSA signature as JWTs carry it (r then s, fixed width), from openssl's DER."""

    def read(offset: int) -> tuple[int, int]:
        if offset >= len(signature):
            raise ValueError("truncated signature")
        length = signature[offset]
        if length < 0x80:
            return length, offset + 1
        count = length & 0x7F
        return int.from_bytes(signature[offset + 1 : offset + 1 + count], "big"), offset + 1 + count

    if not signature or signature[0] != 0x30:
        raise ValueError("not a DER signature")
    _, offset = read(1)
    numbers = []
    for _ in range(2):
        if offset >= len(signature) or signature[offset] != 0x02:
            raise ValueError("not a DER signature")
        length, offset = read(offset + 1)
        number = signature[offset : offset + length].lstrip(b"\x00")
        if len(number) > size or offset + length > len(signature):
            raise ValueError("not a P-256 signature")
        numbers.append(number.rjust(size, b"\x00"))
        offset += length
    return b"".join(numbers)


def sign(key_path: str, message: bytes) -> bytes:
    done = subprocess.run([openssl(), "dgst", "-sha256", "-sign", key_path], input=message, capture_output=True)
    if done.returncode != 0:
        raise Failure(
            "openssl could not sign with the App Store Connect key: the APP_STORE_CONNECT_API_KEY_P8 secret "
            "is not the key's .p8 file."
        )
    try:
        return der_to_raw(done.stdout)
    except ValueError as error:
        raise Failure(f"The App Store Connect key did not give an ES256 signature ({error}).") from error


def make_token(key_id: str, issuer: str, key_path: str, now: float) -> str:
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    claims = {"iss": issuer, "iat": int(now), "exp": int(now) + 900, "aud": "appstoreconnect-v1"}
    signing = ".".join(b64url(json.dumps(part, separators=(",", ":")).encode()) for part in (header, claims))
    return signing + "." + b64url(sign(key_path, signing.encode("ascii")))


# ---- The API ---------------------------------------------------------------------------


def tls_context() -> ssl.SSLContext:
    context = ssl.create_default_context()
    # A Python built without a certificate bundle of its own still has macOS's.
    if not context.cert_store_stats().get("x509_ca") and os.path.exists("/etc/ssl/cert.pem"):
        context.load_verify_locations("/etc/ssl/cert.pem")
    return context


def https(method: str, url: str, headers: dict, body: bytes | None) -> tuple[int, bytes]:
    request = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=60, context=tls_context()) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


class Client:
    """JSON over HTTPS with the key's token; `transport`, `clock` and `sleep` are the tests'."""

    def __init__(self, key_id, issuer, key_path, base=BASE_URL, transport=https, clock=time.time, sleep=time.sleep):
        self.key_id, self.issuer, self.key_path = key_id, issuer, key_path
        self.base, self.transport, self.clock, self.sleep = base.rstrip("/"), transport, clock, sleep
        self.token, self.token_at = "", 0.0

    @classmethod
    def from_environment(cls) -> "Client":
        values = {name: os.environ.get(name, "").strip() for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH")}
        missing = [name for name, value in values.items() if not value]
        if missing:
            raise Failure("Missing " + ", ".join(missing) + " in the environment.")
        return cls(values["ASC_KEY_ID"], values["ASC_ISSUER_ID"], values["ASC_KEY_PATH"], base=os.environ.get("ASC_BASE_URL") or BASE_URL)

    def bearer(self, fresh: bool = False) -> str:
        if fresh or not self.token or self.clock() - self.token_at > 600:
            self.token, self.token_at = make_token(self.key_id, self.issuer, self.key_path, self.clock()), self.clock()
        return self.token

    def request(self, method: str, path: str, params: dict | None = None, body: dict | None = None):
        url = path if path.startswith("https://") or path.startswith("http://") else self.base + path
        if not url.startswith(self.base + "/"):
            raise Failure(f"Refusing to send the App Store Connect token to {url.split('?')[0]}.")
        if params:
            url += ("&" if "?" in url else "?") + urllib.parse.urlencode(params)
        shown = urllib.parse.urlsplit(url).path
        data = json.dumps(body).encode() if body is not None else None
        refreshed = False
        for attempt in range(6):
            headers = {"Authorization": "Bearer " + self.bearer(), "Accept": "application/json"}
            if data is not None:
                headers["Content-Type"] = "application/json"
            try:
                status, raw = self.transport(method, url, headers, data)
            except (urllib.error.URLError, OSError) as error:
                if attempt == 5:
                    raise Failure(f"Could not reach App Store Connect ({method} {shown}): {error}") from error
                self.sleep(min(60, 2 ** (attempt + 1)))
                continue
            if status == 401 and not refreshed:
                refreshed = True
                self.bearer(fresh=True)
                continue
            if status in (429, 500, 502, 503, 504) and attempt < 5:
                self.sleep(min(60, 2 ** (attempt + 1)))
                continue
            try:
                document = json.loads(raw) if raw.strip() else {}
            except ValueError:
                document = {}
            if 200 <= status < 300:
                return document
            if status == 401:
                raise Failure(
                    "App Store Connect refused the API key (401). Check the APP_STORE_CONNECT_KEY_ID and "
                    "APP_STORE_CONNECT_ISSUER_ID secrets, that the .p8 is that key's, and that the key is not revoked."
                )
            raise ApiError(status, document.get("errors") or [], method, shown)
        raise Failure(f"App Store Connect kept failing ({method} {shown}).")

    def get(self, path: str, params: dict | None = None):
        return self.request("GET", path, params)

    def get_all(self, path: str, params: dict | None = None, pages: int = 20) -> list:
        items: list = []
        for _ in range(pages):
            document = self.request("GET", path, params)
            items += document.get("data") or []
            path, params = (document.get("links") or {}).get("next"), None
            if not path:
                break
        return items


# ---- The app, the group, the builds ----------------------------------------------------


def find_app(client: Client, bundle_id: str) -> dict:
    apps = client.get_all("/v1/apps", {"filter[bundleId]": bundle_id, "fields[apps]": "bundleId,name", "limit": 200})
    for app in apps:
        if app["attributes"].get("bundleId") == bundle_id:
            return app
    raise Failure(
        f"App Store Connect has no app with the bundle ID {bundle_id} that this API key can see. Create the app "
        "record for it (Apps › +), or set the IOS_BUNDLE_ID variable to the app's own bundle ID."
    )


def find_external_group(client: Client, app_id: str, name: str) -> dict:
    """The group of that exact name, and only if App Store Connect says it is external."""
    groups = client.get_all("/v1/betaGroups", {"filter[app]": app_id, "fields[betaGroups]": "name,isInternalGroup", "limit": 200})
    named = [group for group in groups if group["attributes"].get("name") == name]
    external = [group for group in named if group["attributes"].get("isInternalGroup") is False]
    if not named:
        outside = sum(1 for group in groups if group["attributes"].get("isInternalGroup") is False)
        raise Failure(
            f'The app has no TestFlight group named "{name}" (it has {len(groups)}, {outside} of them external; names '
            "must match exactly, capitals included). Create the external group in App Store Connect › TestFlight, or "
            "set the TESTFLIGHT_EXTERNAL_GROUP variable to its name."
        )
    if not external:
        raise Failure(
            f'"{name}" is an internal TestFlight group. This workflow only gives builds to an external group: name '
            "one in the TESTFLIGHT_EXTERNAL_GROUP variable."
        )
    if len(external) > 1:
        raise Failure(f'The app has {len(external)} external TestFlight groups named "{name}"; rename one of them.')
    return external[0]


def version_key(version: str) -> tuple:
    parts = (version or "").split(".")
    return tuple(int(part) for part in parts) if all(part.isdigit() for part in parts) else ()


def highest_build(client: Client, app_id: str) -> tuple:
    """The highest build number among the app's 200 latest uploads, of any version."""
    builds = client.get("/v1/builds", {
        "filter[app]": app_id, "sort": "-uploadedDate", "limit": 200, "fields[builds]": "version",
        "filter[processingState]": "PROCESSING,FAILED,INVALID,VALID",
    }).get("data") or []
    return max((version_key(build["attributes"].get("version", "")) for build in builds), default=())


def next_build_number(wanted: int, highest: tuple) -> int:
    """`wanted`, or one past the highest already uploaded: Apple takes only a higher one."""
    return max(wanted, highest[0] + 1) if highest else wanted


def what_to_test(message: str, commit: str = "") -> str:
    lines = [line.rstrip() for line in message.strip().splitlines() if not TRAILERS.match(line.strip())]
    text = re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()
    tail = f"Commit {commit[:7]}." if commit else ""
    if not text:
        return tail or "A new build."
    room = WHAT_TO_TEST_LIMIT - (len(tail) + 2 if tail else 0)
    if len(text) > room:
        text = text[: room - 1].rstrip() + "…"
    return f"{text}\n\n{tail}" if tail else text


def review_information_gaps(client: Client, app_id: str) -> list:
    """What Beta App Review asks for and the app lacks. Names of fields only, never values."""
    gaps = []
    detail = (client.get(f"/v1/apps/{app_id}/betaAppReviewDetail").get("data") or {}).get("attributes") or {}
    for field, label in (("contactFirstName", "first name"), ("contactLastName", "last name"), ("contactPhone", "phone"), ("contactEmail", "email")):
        if not detail.get(field):
            gaps.append(f"Beta App Review contact {label}")
    localizations = client.get_all(f"/v1/apps/{app_id}/betaAppLocalizations", {"limit": 50})
    if not any((item.get("attributes") or {}).get("description") for item in localizations):
        gaps.append("Beta App Description")
    if not any((item.get("attributes") or {}).get("feedbackEmail") for item in localizations):
        gaps.append("Feedback Email")
    return gaps


# ---- Signing the upload ----------------------------------------------------------------


def archived_bundle_ids(archive: str) -> list:
    """Bundle identifiers of the archived app and of each extension in it: every one needs a profile."""
    found = []
    for folder, names, _ in os.walk(os.path.join(archive, "Products", "Applications")):
        names.sort()
        for name in names:
            if name.endswith((".app", ".appex")):
                try:
                    with open(os.path.join(folder, name, "Info.plist"), "rb") as file:
                        identifier = plistlib.load(file).get("CFBundleIdentifier")
                except (OSError, ValueError) as error:
                    raise Failure(f"Could not read {name}'s Info.plist in the archive ({error}).") from error
                if identifier and identifier not in found:
                    found.append(identifier)
    if not found:
        raise Failure(f"The archive at {archive} has no app in Products/Applications.")
    return found


def certificate_request(directory: str) -> str:
    """A new RSA key in `directory` (owner-only), and the request for a certificate of it."""
    key, request = os.path.join(directory, "distribution.key"), os.path.join(directory, "distribution.csr")
    os.close(os.open(key, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600))
    for command in (["genrsa", "-out", key, "2048"], ["req", "-new", "-key", key, "-subj", "/CN=TestFlight workflow", "-out", request]):
        done = subprocess.run([openssl(), *command], capture_output=True, text=True)
        if done.returncode != 0:
            raise Failure(f"openssl {command[0]} could not make the distribution certificate's key and request: {done.stderr.strip()[-300:]}")
    with open(request, encoding="ascii") as file:
        return file.read()


def distribution_signing(args, client: Client | None = None) -> dict:
    """What the export signs with: a distribution certificate whose key is made here, and an App
    Store profile of it for the app and each extension. Writes them into `--dir` with the export
    options that name them. `state.json` there lists what was made from the moment it exists, so
    `remove-distribution-signing` can take it all back whatever happens next."""
    client = client or Client.from_environment()
    identifiers = archived_bundle_ids(args.archive)
    os.makedirs(args.dir, mode=0o700, exist_ok=True)
    state = {"certificate": "", "profiles": []}

    def save() -> None:
        with open(os.path.join(args.dir, "state.json"), "w", encoding="utf-8") as file:
            json.dump(state, file)

    known: dict = {}
    for item in client.get_all("/v1/bundleIds", {"filter[identifier]": ",".join(identifiers), "fields[bundleIds]": "identifier,platform", "limit": 200}):
        attributes = item.get("attributes") or {}
        if attributes.get("platform") != "MAC_OS":
            known.setdefault(attributes.get("identifier"), item["id"])
    missing = [identifier for identifier in identifiers if identifier not in known]
    if missing:
        raise Failure("The team has no App ID for " + ", ".join(missing) + " that this API key can see (Certificates, Identifiers & Profiles › Identifiers).")

    try:
        certificate = client.request("POST", "/v1/certificates", body={"data": {"type": "certificates", "attributes": {
            "certificateType": "DISTRIBUTION", "csrContent": certificate_request(args.dir)}}})["data"]
    except ApiError as error:
        raise Failure(
            f"App Store Connect did not make a distribution certificate: {error.text}. The API key needs the App Manager "
            "or Admin role, and a team holds only a few distribution certificates at a time: revoke one nobody uses "
            "under Certificates, Identifiers & Profiles › Certificates."
        ) from error
    state["certificate"] = certificate["id"]
    save()
    with open(os.path.join(args.dir, "distribution.cer"), "wb") as file:
        file.write(base64.b64decode(certificate["attributes"]["certificateContent"]))

    run = "-".join(part for part in (os.environ.get("GITHUB_RUN_ID"), os.environ.get("GITHUB_RUN_ATTEMPT")) if part) or str(int(client.clock()))
    profiles = {}
    for identifier in identifiers:
        name = f"TestFlight workflow {run} {identifier}"
        try:
            profile = client.request("POST", "/v1/profiles", body={"data": {
                "type": "profiles", "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
                "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": known[identifier]}},
                                  "certificates": {"data": [{"type": "certificates", "id": certificate["id"]}]}}}})["data"]
        except ApiError as error:
            raise Failure(f"App Store Connect did not make an App Store profile for {identifier}: {error.text}.") from error
        state["profiles"].append(profile["id"])
        save()
        uuid = re.sub(r"[^0-9A-Za-z-]", "", profile["attributes"].get("uuid") or profile["id"])
        with open(os.path.join(args.dir, uuid + ".mobileprovision"), "wb") as file:
            file.write(base64.b64decode(profile["attributes"]["profileContent"]))
        profiles[identifier] = name

    options = {
        "method": "app-store-connect", "destination": "export", "teamID": args.team,
        "signingStyle": "manual", "signingCertificate": "Apple Distribution", "provisioningProfiles": profiles,
        "manageAppVersionAndBuildNumber": False, "testFlightInternalTestingOnly": False, "uploadSymbols": True,
    }
    with open(args.export_options, "wb") as file:
        plistlib.dump(options, file)
    print(f"Made a distribution certificate and {len(profiles)} App Store profile(s): " + ", ".join(identifiers) + ".")
    return options


def remove_distribution_signing(args, client: Client | None = None) -> int:
    """Deletes the profiles and revokes the certificate `distribution-signing` made: the
    certificate's key dies with this runner. Returns how many it could not remove."""
    try:
        with open(os.path.join(args.dir, "state.json"), encoding="utf-8") as file:
            state = json.load(file)
    except (OSError, ValueError):
        print("This run made no distribution certificate.")
        return 0
    client = client or Client.from_environment()
    paths = [f"/v1/profiles/{profile}" for profile in state.get("profiles") or []]
    if state.get("certificate"):
        paths.append(f"/v1/certificates/{state['certificate']}")
    left = 0
    for path in paths:
        try:
            client.request("DELETE", path)
        except ApiError as error:
            if error.status != 404:
                left += 1
                annotate("warning", f"Could not remove this run's {path.split('/')[2][:-1]} ({error.text}): remove it under Certificates, Identifiers & Profiles.")
    print(f"Removed {len(paths) - left} of this run's {len(paths)} profiles and distribution certificate.")
    return left


# ---- Commands --------------------------------------------------------------------------


def print_what_to_test(args) -> None:
    """Bytes in and out, so the notes are UTF-8 whatever locale the build machine has."""
    message = sys.stdin.buffer.read().decode("utf-8", "replace")
    sys.stdout.buffer.write((what_to_test(message, args.commit or "") + "\n").encode("utf-8"))


def write_key(args) -> None:
    pem = normalize_p8(os.environ.get("APP_STORE_CONNECT_API_KEY_P8", ""))
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), mode=0o700, exist_ok=True)
    descriptor = os.open(args.out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w", encoding="ascii") as file:
        file.write(pem)
    sign(args.out, b"check")
    print("The App Store Connect key is a private key openssl can sign with.")


def preflight(args, client: Client | None = None) -> int:
    client = client or Client.from_environment()
    app = find_app(client, args.bundle_id)
    group = find_external_group(client, app["id"], args.group)
    print(f'App: {app["attributes"].get("name")} ({args.bundle_id}). Group: "{group["attributes"]["name"]}", external.')
    try:
        gaps = review_information_gaps(client, app["id"])
    except (ApiError, Failure) as error:
        gaps = []
        print(f"Could not read the app's Beta App Review information ({error}); going on.")
    if gaps:
        annotate("warning", "App Store Connect › TestFlight › Test Information is missing: " + ", ".join(gaps)
                 + ". Apple needs it before a build can go to external testers.")
    highest = highest_build(client, app["id"])
    number = next_build_number(args.build, highest)
    if number != args.build:
        print(f"Build {'.'.join(map(str, highest))} is already on App Store Connect, so this one is {number}, not {args.build}.")
    print(f"Build number: {number}")
    append("GITHUB_OUTPUT", f"build-number={number}\n")
    return number


def wait_for_build(client: Client, app_id: str, args) -> dict:
    """The uploaded build once Apple has processed it."""
    start = client.clock()
    seen = False
    while True:
        builds = client.get("/v1/builds", {
            "filter[app]": app_id, "filter[version]": str(args.build),
            "filter[preReleaseVersion.version]": args.marketing_version, "filter[preReleaseVersion.platform]": "IOS",
            "filter[processingState]": "PROCESSING,FAILED,INVALID,VALID", "limit": 10,
        }).get("data") or []
        builds = [build for build in builds if build["attributes"].get("version") == str(args.build)]
        waited = client.clock() - start
        if builds:
            seen = True
            state = builds[0]["attributes"].get("processingState")
            if state == "VALID":
                return builds[0]
            if state in ("FAILED", "INVALID"):
                raise Failure(
                    f"Apple could not process build {args.marketing_version} ({args.build}): {state}. The email Apple "
                    "sends the team, and App Store Connect › TestFlight, say why."
                )
            print(f"Build {args.build} is {state} ({int(waited)} s).", flush=True)
        else:
            if waited > args.appear_minutes * 60:
                raise Failure(
                    f"Build {args.marketing_version} ({args.build}) did not show up in App Store Connect within "
                    f"{args.appear_minutes} minutes of the upload. Read the upload step's output, and the email Apple "
                    "sends when it refuses a build."
                )
            print(f"Build {args.build} is not on App Store Connect yet ({int(waited)} s).", flush=True)
        if waited > args.timeout_minutes * 60:
            raise Failure(
                f"Build {args.marketing_version} ({args.build}) was still {'processing' if seen else 'missing'} after "
                f"{args.timeout_minutes} minutes. Run the workflow again once Apple has finished: the next run uploads a new build."
            )
        client.sleep(args.poll_seconds)


def wait_for_external_state(client: Client, build_id: str, args, start: float) -> str:
    while True:
        detail = (client.get(f"/v1/builds/{build_id}/buildBetaDetail").get("data") or {}).get("attributes") or {}
        state = detail.get("externalBuildState") or "PROCESSING"
        if state != "PROCESSING":
            return state
        if client.clock() - start > args.timeout_minutes * 60:
            raise Failure(f"Build {args.build}'s TestFlight details were still processing after {args.timeout_minutes} minutes.")
        print("The build's TestFlight details are still processing.", flush=True)
        client.sleep(args.poll_seconds)


def set_what_to_test(client: Client, build_id: str, text: str) -> None:
    localizations = client.get_all(f"/v1/builds/{build_id}/betaBuildLocalizations", {"limit": 50})
    for item in localizations:
        client.request("PATCH", f"/v1/betaBuildLocalizations/{item['id']}", body={
            "data": {"type": "betaBuildLocalizations", "id": item["id"], "attributes": {"whatsNew": text}}})
    if not localizations:
        client.request("POST", "/v1/betaBuildLocalizations", body={"data": {
            "type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": text},
            "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})


def other_build_in_review(client: Client, app_id: str, build_id: str) -> bool:
    try:
        builds = client.get("/v1/builds", {
            "filter[app]": app_id, "filter[betaAppReviewSubmission.betaReviewState]": "WAITING_FOR_REVIEW,IN_REVIEW",
            "filter[expired]": "false", "fields[builds]": "version", "limit": 10,
        }).get("data") or []
    except ApiError:
        return False
    return any(build["id"] != build_id for build in builds)


def submit_for_review(client: Client, app_id: str, build_id: str, state: str, label: str) -> str:
    """Sends the build to Beta App Review when it needs it. Returns what happened, for the summary."""
    if state in SUBMITTED:
        return f"already past submission ({state})"
    if state != "READY_FOR_BETA_SUBMISSION":
        hints = {
            "MISSING_EXPORT_COMPLIANCE": "answer the export compliance question for it in App Store Connect › TestFlight "
            "(the app's Info.plist declares ITSAppUsesNonExemptEncryption, so Apple should not ask)",
            "BETA_REJECTED": "Beta App Review rejected it: App Store Connect › TestFlight says why",
            "EXPIRED": "it has expired",
        }
        raise Failure(f"Build {label} cannot go to external testers: its state is {state}"
                      + (f" ({hints[state]})." if state in hints else "."))
    busy = "another build of the app is in Beta App Review, and Apple takes one at a time"
    if other_build_in_review(client, app_id, build_id):
        return "waiting: " + busy
    try:
        client.request("POST", "/v1/betaAppReviewSubmissions", body={"data": {
            "type": "betaAppReviewSubmissions", "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})
    except ApiError as error:
        if error.mentions(r"ANOTHER_BUILD_IN_REVIEW|another build is (already )?in review"):
            return "waiting: " + busy
        if error.mentions(r"already (been )?submitted|ALREADY_SUBMITTED|ALREADY_EXISTS"):
            return "already submitted"
        raise Failure(
            f"Apple did not take build {label} for Beta App Review: {error.text}. The usual cause is App Store Connect › "
            "TestFlight › Test Information (Beta App Description, Feedback Email, the review contact, sign-in notes): "
            "fill it in, then run the workflow again."
        ) from error
    return "submitted for Beta App Review"


def add_to_group(client: Client, group: dict, build_id: str) -> None:
    if group["attributes"].get("isInternalGroup") is not False:
        raise Failure("Refusing to give the build to a TestFlight group that is not external.")
    try:
        client.request("POST", f"/v1/betaGroups/{group['id']}/relationships/builds", body={"data": [{"type": "builds", "id": build_id}]})
    except ApiError as error:
        if not (error.status == 409 and error.mentions(r"already")):
            raise


def distribute(args, client: Client | None = None) -> None:
    client = client or Client.from_environment()
    label = f"{args.marketing_version} ({args.build})"
    app = find_app(client, args.bundle_id)
    group = find_external_group(client, app["id"], args.group)
    start = client.clock()
    build = wait_for_build(client, app["id"], args)
    state = wait_for_external_state(client, build["id"], args, start)
    print(f"Build {label} is processed; for external testers it is {state}.", flush=True)

    notes = "left as it was"
    if args.notes_file:
        with open(args.notes_file, encoding="utf-8", errors="replace") as file:
            text = what_to_test(file.read(), args.commit or "")
        try:
            set_what_to_test(client, build["id"], text)
            notes = "set from the commit message"
        except ApiError as error:
            notes = "not set"
            annotate("warning", f"Could not set What to Test on build {label}: {error.text}")

    review = submit_for_review(client, app["id"], build["id"], state, label)
    add_to_group(client, group, build["id"])
    final = wait_for_external_state(client, build["id"], args, start)
    name = group["attributes"]["name"]
    if review.startswith("waiting"):
        annotate("warning", f'Build {label} is uploaded and in the group "{name}", but not sent to Beta App Review: {review}. '
                 "Testers get it once it is submitted: the next run submits its own build, or submit this one in App Store Connect › TestFlight.")
    summarize(
        f"### TestFlight: {label}\n\n"
        f"- App: {app['attributes'].get('name')} (`{args.bundle_id}`)\n"
        f'- External group: "{name}"\n'
        f"- Beta App Review: {review}\n"
        f"- State for external testers: `{final}`\n"
        f"- What to Test: {notes}\n"
    )


def runner_development_serials() -> set:
    """Serial numbers of the development certificates in this Mac's keychains."""
    try:
        found = subprocess.run(["security", "find-certificate", "-a", "-p"], capture_output=True, text=True).stdout
    except OSError:
        found = ""
    serials = set()
    for pem in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", found, re.DOTALL):
        shown = subprocess.run([openssl(), "x509", "-noout", "-serial", "-subject"], input=pem + "\n", capture_output=True, text=True).stdout
        serial = re.search(r"serial=([0-9A-Fa-f]+)", shown)
        if serial and re.search(r"Apple Development|iPhone Developer|iOS Development", shown):
            serials.add(serial.group(1).upper().lstrip("0"))
    return serials


def revoke_runner_certificates(args, client: Client | None = None, serials: set | None = None) -> int:
    """Xcode makes a development certificate to archive with, and its private key dies with this
    runner. Revoke exactly those, so they do not pile up in the team's account."""
    serials = runner_development_serials() if serials is None else serials
    if not serials:
        print("This runner made no development certificate.")
        return 0
    client = client or Client.from_environment()
    certificates = client.get_all("/v1/certificates", {
        "filter[certificateType]": ",".join(sorted(DEVELOPMENT_CERTIFICATES)),
        "fields[certificates]": "serialNumber,certificateType", "limit": 200})
    revoked = 0
    for certificate in certificates:
        attributes = certificate.get("attributes") or {}
        serial = (attributes.get("serialNumber") or "").upper().lstrip("0")
        if attributes.get("certificateType") in DEVELOPMENT_CERTIFICATES and serial and serial in serials:
            client.request("DELETE", f"/v1/certificates/{certificate['id']}")
            revoked += 1
    print(f"Revoked {revoked} development certificate(s) made on this runner.")
    return revoked


def main(argv: list | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    key = commands.add_parser("key")
    key.add_argument("--out", required=True)
    key.set_defaults(run=write_key)
    for name, run in (("preflight", preflight), ("distribute", distribute)):
        command = commands.add_parser(name)
        command.add_argument("--bundle-id", required=True)
        command.add_argument("--group", required=True)
        command.add_argument("--marketing-version", required=True)
        command.add_argument("--build", required=True, type=int)
        command.set_defaults(run=run)
        if name == "distribute":
            command.add_argument("--notes-file")
            command.add_argument("--commit")
            command.add_argument("--timeout-minutes", type=int, default=40)
            command.add_argument("--appear-minutes", type=int, default=20)
            command.add_argument("--poll-seconds", type=int, default=30)
    signing = commands.add_parser("distribution-signing")
    signing.add_argument("--archive", required=True)
    signing.add_argument("--team", required=True)
    signing.add_argument("--dir", required=True)
    signing.add_argument("--export-options", required=True)
    signing.set_defaults(run=distribution_signing)
    removal = commands.add_parser("remove-distribution-signing")
    removal.add_argument("--dir", required=True)
    removal.set_defaults(run=remove_distribution_signing)
    commands.add_parser("revoke-runner-certificates").set_defaults(run=revoke_runner_certificates)
    notes = commands.add_parser("what-to-test")
    notes.add_argument("--commit")
    notes.set_defaults(run=print_what_to_test)
    args = parser.parse_args(argv)
    try:
        args.run(args)
    except (Failure, ApiError) as error:
        annotate("error", str(error))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
