"""Submit the latest eligible main archive. Read-only unless --submit is explicit."""

import argparse
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


ROOT = Path(__file__).resolve().parents[1]
API_ORIGIN = "https://api.appstoreconnect.apple.com"
TERMINAL_STATES = {"READY_FOR_DISTRIBUTION", "REPLACED_WITH_NEW_VERSION"}
DRAFT_STATES = {"PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW"}
REVIEW_STATES = {
    "ACCEPTED",
    "IN_REVIEW",
    "PENDING_APPLE_RELEASE",
    "PENDING_DEVELOPER_RELEASE",
    "PROCESSING_FOR_DISTRIBUTION",
    "WAITING_FOR_REVIEW",
}


class ReleaseError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise ReleaseError(message)


def version_tuple(value):
    require(bool(re.fullmatch(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?", value)), "Unexpected Apple version format.")
    parts = tuple(int(part) for part in value.split("."))
    return parts + (0,) * (3 - len(parts))


def read_archived_config(sha):
    require(bool(re.fullmatch(r"[a-f0-9]{40}", sha)), "Cloud build has no valid source commit.")
    result = subprocess.run(
        ["git", "merge-base", "--is-ancestor", sha, "HEAD"],
        cwd=ROOT,
        check=False,
        capture_output=True,
    )
    require(result.returncode == 0, "Cloud build source is not in checked-out main history.")
    result = subprocess.run(
        ["git", "show", f"{sha}:release/app-store.json"],
        cwd=ROOT,
        check=False,
        capture_output=True,
        text=True,
    )
    require(result.returncode == 0, "Archive predates release configuration; raise the minimum build number.")
    return json.loads(result.stdout)


def encode64(value):
    return base64.urlsafe_b64encode(value).rstrip(b"=").decode()


def make_token(environment):
    for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY"):
        require(bool(environment.get(name)), f"Missing credential: {name}.")
    now = int(time.time())
    header = {"alg": "ES256", "kid": environment["ASC_KEY_ID"], "typ": "JWT"}
    payload = {"iss": environment["ASC_ISSUER_ID"], "iat": now - 30, "exp": now + 600, "aud": "appstoreconnect-v1"}
    unsigned = ".".join(encode64(json.dumps(value, separators=(",", ":")).encode()) for value in (header, payload))
    scratch = ROOT / "runs/app-store-automation"
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        key_path = Path(directory) / "key.p8"
        with open(key_path, "w", opener=lambda path, flags: os.open(path, flags, 0o600)) as key_file:
            key_file.write(environment["ASC_PRIVATE_KEY"])
        result = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", str(key_path)],
            input=unsigned.encode(),
            capture_output=True,
            check=False,
        )
    require(result.returncode == 0, "Could not sign with ASC_PRIVATE_KEY; supply an App Store Connect P-256 .p8 key.")
    signature = result.stdout
    require(len(signature) > 6 and signature[0] == 0x30 and signature[1] == len(signature) - 2, "Invalid ES256 DER signature.")
    offset = 2
    integers = []
    for _ in range(2):
        require(offset + 2 <= len(signature) and signature[offset] == 2, "Invalid ES256 integer.")
        length = signature[offset + 1]
        integer = signature[offset + 2:offset + 2 + length].lstrip(b"\x00")
        require(0 < len(integer) <= 32, "ASC_PRIVATE_KEY must use P-256.")
        integers.append(integer.rjust(32, b"\x00"))
        offset += 2 + length
    require(offset == len(signature), "Invalid ES256 signature length.")
    return f"{unsigned}.{encode64(b''.join(integers))}"


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, request, file_pointer, code, message, headers, new_url):
        raise ReleaseError("Apple API redirected; credentials were not forwarded.")


class AppleAPI:
    def __init__(self, token, writable=False):
        self.token = token
        self.writable = writable
        self.opener = build_opener(NoRedirect())

    def request(self, method, path, params=None, data=None):
        require(method == "GET" or self.writable, "Read-only mode prohibits Apple API writes.")
        url = API_ORIGIN + path if path.startswith("/") else path
        require(urlsplit(url).scheme == "https" and urlsplit(url).netloc == "api.appstoreconnect.apple.com", "Untrusted Apple API URL.")
        if params:
            url += "?" + urlencode(params)
        body = json.dumps({"data": data}).encode() if data is not None else None
        request = Request(url, data=body, method=method, headers={
            "Authorization": f"Bearer {self.token}",
            "Content-Type": "application/json",
            "User-Agent": "Mozilla/5.0",
        })
        try:
            with self.opener.open(request, timeout=60) as response:
                return json.load(response)
        except HTTPError as error:
            try:
                errors = json.load(error).get("errors", [])
                details = "; ".join(f"{item.get('code')}: {item.get('detail') or item.get('title')}" for item in errors)
            except (ValueError, TypeError):
                details = "No structured Apple error."
            raise ReleaseError(f"Apple API {method} {urlsplit(url).path}: HTTP {error.code}. {details}") from None

    def all(self, path, params=None):
        while path:
            page = self.request("GET", path, params=params)
            yield from page["data"]
            path = page.get("links", {}).get("next")
            params = None


def relationship(resource, name):
    return resource.get("relationships", {}).get(name, {}).get("data")


def resource(kind, identifier, attributes=None, relationships=None):
    data = {"type": kind, "id": identifier}
    if identifier is None:
        del data["id"]
    if attributes is not None:
        data["attributes"] = attributes
    if relationships is not None:
        data["relationships"] = {
            name: {"data": {"type": value[0], "id": value[1]}}
            for name, value in relationships.items()
        }
    return data


def find_uploaded_build(api, run_id, app_id, build_number, expected):
    scope = {
        "filter[app]": app_id,
        "filter[preReleaseVersion.platform]": "IOS",
        "limit": 2,
    }
    cloud_page = api.request("GET", f"/v1/ciBuildRuns/{run_id}/builds", params=scope)
    linked = cloud_page["data"]
    require(
        len(linked) <= 1 and not cloud_page.get("links", {}).get("next"),
        f"Multiple iOS uploads linked to Cloud build {build_number}.",
    )
    linked_id = linked[0]["id"] if linked else None
    filters = {**scope, "include": "preReleaseVersion,appEncryptionDeclaration"}
    if linked_id:
        filters["filter[id]"] = linked_id
    else:
        # An upload can be visible in Builds even when Xcode Cloud omits it.
        filters["filter[preReleaseVersion.version]"] = expected
        filters["filter[version]"] = build_number
    page = api.request("GET", "/v1/builds", params=filters)
    if not page["data"]:
        print(f"No App Store Connect upload found for {expected} ({build_number}); will retry.")
        return None

    require(
        len(page["data"]) == 1 and not page.get("links", {}).get("next"),
        f"Expected exactly one iOS upload for {expected} ({build_number}).",
    )
    build = page["data"][0]
    require(
        not linked_id or build["id"] == linked_id,
        f"App Store Connect returned a different upload for Cloud build {build_number}.",
    )
    included = {(item["type"], item["id"]): item["attributes"] for item in page.get("included", [])}
    train = relationship(build, "preReleaseVersion")
    prerelease = included.get(("preReleaseVersions", train["id"])) if train else None
    require(prerelease, f"App Store Connect omitted the version metadata for build {build_number}.")
    require(
        prerelease["platform"] == "IOS"
        and prerelease["version"] == expected
        and build["attributes"]["version"] == build_number,
        "Archive version was not stamped correctly; do not release this build.",
    )
    return build, included


def choose_build(api, config, minimum, draft, released):
    runs = api.all(f"/v1/ciProducts/{config['ci_product_id']}/buildRuns", {
        "sort": "-number",
        "limit": 200,
        "include": "workflow,sourceBranchOrTag",
        "fields[ciBuildRuns]": "number,sourceCommit,isPullRequestBuild,executionProgress,completionStatus,workflow,sourceBranchOrTag",
        "fields[ciWorkflows]": "name",
        "fields[scmGitReferences]": "name,kind",
    })
    for run in runs:
        attributes = run["attributes"]
        if attributes["number"] < minimum:
            break
        if attributes.get("isPullRequestBuild") is not False:
            continue
        if attributes.get("executionProgress") != "COMPLETE" or attributes.get("completionStatus") != "SUCCEEDED":
            continue
        workflow = relationship(run, "workflow")
        branch = relationship(run, "sourceBranchOrTag")
        require(workflow and branch, "Cloud build is missing workflow or branch provenance.")
        workflow_data = api.request("GET", f"/v1/ciWorkflows/{workflow['id']}", params={"fields[ciWorkflows]": "name"})["data"]
        branch_data = api.request("GET", f"/v1/scmGitReferences/{branch['id']}", params={"fields[scmGitReferences]": "name,kind"})["data"]
        if workflow_data["attributes"]["name"] != config["workflow_name"]:
            continue
        if branch_data["attributes"].get("name") != "main" or branch_data["attributes"].get("kind") != "BRANCH":
            continue
        archived = read_archived_config(attributes.get("sourceCommit", {}).get("commitSha", ""))
        require(archived["app_id"] == config["app_id"], "Archive app ID differs from release configuration.")
        expected = f"{archived['version_prefix']}.{attributes['number']}"
        if draft and draft["attributes"]["versionString"] != expected:
            continue
        if not draft and version_tuple(expected) <= released:
            print("No newer archive than the released App Store version.")
            return None
        upload = find_uploaded_build(api, run["id"], config["app_id"], str(attributes["number"]), expected)
        if upload is None:
            return None
        build, included = upload
        build_attributes = build["attributes"]
        require(build_attributes.get("buildAudienceType") == "APP_STORE_ELIGIBLE", "Archive is internal-only; use App Store Connect distribution preparation.")
        require(build_attributes.get("expired") is False, "App Store build has expired.")
        if build_attributes.get("processingState") == "PROCESSING":
            print(f"Waiting for build {expected} to finish processing.")
            return None
        require(build_attributes.get("processingState") == "VALID", "App Store processing failed; inspect this build in App Store Connect.")
        require(isinstance(build_attributes.get("usesNonExemptEncryption"), bool), "Export compliance is unanswered; resolve it in App Store Connect.")
        if build_attributes["usesNonExemptEncryption"]:
            declaration = relationship(build, "appEncryptionDeclaration")
            approval = included.get(("appEncryptionDeclarations", declaration["id"]), {}) if declaration else {}
            require(approval.get("appEncryptionDeclarationState") == "APPROVED", "Non-exempt encryption requires an approved export declaration in App Store Connect.")
        if draft:
            require(relationship(draft, "build") == {"type": "builds", "id": build["id"]}, "Existing draft does not belong to this automation's archive; resolve it manually.")
        return build, expected, archived
    require(draft is None, "Existing draft has no matching eligible automation archive; resolve it manually.")
    print("No eligible successful main archive since the activation minimum.")
    return None


def submit(api, config, minimum):
    versions = list(api.all(f"/v1/apps/{config['app_id']}/appStoreVersions", {
        "filter[platform]": "IOS",
        "include": "build",
        "fields[appStoreVersions]": "versionString,appVersionState,releaseType,build",
        "limit": 200,
    }))
    pending = [version for version in versions if version["attributes"]["appVersionState"] not in TERMINAL_STATES]
    require(len(pending) <= 1, "Multiple unfinished iOS versions exist; resolve them in App Store Connect.")
    draft = pending[0] if pending else None
    if draft and draft["attributes"]["appVersionState"] not in DRAFT_STATES:
        state = draft["attributes"]["appVersionState"]
        require(state in REVIEW_STATES, f"Version {draft['attributes']['versionString']} needs attention: {state}.")
        print(f"Queued: existing version {draft['attributes']['versionString']} is {state}; it remains unchanged.")
        return
    released = max((version_tuple(version["attributes"]["versionString"]) for version in versions if version["attributes"]["appVersionState"] in TERMINAL_STATES), default=(0, 0, 0))
    selected = choose_build(api, config, minimum, draft, released)
    if selected is None:
        return
    build, version_string, archived = selected
    default_notes = archived["whats_new"]
    require(isinstance(default_notes, str) and 0 < len(default_notes.strip()) <= 4000, "Release notes must contain 1–4000 characters.")
    reviews = list(api.all(f"/v1/apps/{config['app_id']}/reviewSubmissions", {"filter[platform]": "IOS", "limit": 200}))
    open_reviews = [review for review in reviews if review["attributes"]["state"] != "COMPLETE"]
    require(len(open_reviews) <= 1, "Multiple open review submissions exist; inspect App Store Connect.")
    review = open_reviews[0] if open_reviews else None
    items = list(api.all(f"/v1/reviewSubmissions/{review['id']}/items", {"include": "appStoreVersion"})) if review else []
    if review:
        require(review["attributes"]["state"] == "READY_FOR_REVIEW", "Another review submission is active; no changes made.")
        require(not items or (draft and len(items) == 1 and relationship(items[0], "appStoreVersion") == {"type": "appStoreVersions", "id": draft["id"]}), "Review contains other items; resolve it manually.")
    print(f"Selected App Store version {version_string}, build {build['attributes']['version']}; automatic release after approval.")
    if not api.writable:
        print("Read-only check complete. No metadata, submission or release was changed.")
        return
    if draft is None:
        draft = api.request("POST", "/v1/appStoreVersions", data=resource("appStoreVersions", None, {
            "platform": "IOS",
            "versionString": version_string,
            "releaseType": "AFTER_APPROVAL",
        }, {"app": ("apps", config["app_id"]), "build": ("builds", build["id"])}))["data"]
    localizations = list(api.all(f"/v1/appStoreVersions/{draft['id']}/appStoreVersionLocalizations"))
    require(bool(localizations), "New version has no inherited localizations; complete required App Store metadata before retrying.")
    note_updates = []
    for localization in localizations:
        attributes = localization["attributes"]
        require(attributes.get("description") and attributes.get("supportUrl"), f"Required description/support URL missing for {attributes['locale']}.")
        notes = archived.get("localized_whats_new", {}).get(attributes["locale"], default_notes)
        require(isinstance(notes, str) and 0 < len(notes.strip()) <= 4000, f"Invalid release notes for {attributes['locale']}.")
        note_updates.append((localization["id"], notes))
    for identifier, notes in note_updates:
        api.request("PATCH", f"/v1/appStoreVersionLocalizations/{identifier}", data=resource("appStoreVersionLocalizations", identifier, {"whatsNew": notes}))
    api.request("PATCH", f"/v1/appStoreVersions/{draft['id']}", data=resource("appStoreVersions", draft["id"], {"releaseType": "AFTER_APPROVAL"}))
    if review is None:
        review = api.request("POST", "/v1/reviewSubmissions", data=resource("reviewSubmissions", None, {"platform": "IOS"}, {"app": ("apps", config["app_id"])}))["data"]
    if not items:
        api.request("POST", "/v1/reviewSubmissionItems", data=resource("reviewSubmissionItems", None, relationships={"reviewSubmission": ("reviewSubmissions", review["id"]), "appStoreVersion": ("appStoreVersions", draft["id"])}))
    final_items = list(api.all(f"/v1/reviewSubmissions/{review['id']}/items", {"include": "appStoreVersion"}))
    require(len(final_items) == 1 and relationship(final_items[0], "appStoreVersion") == {"type": "appStoreVersions", "id": draft["id"]}, "Review items changed; refusing to submit unrelated content.")
    result = api.request("PATCH", f"/v1/reviewSubmissions/{review['id']}", data=resource("reviewSubmissions", review["id"], {"submitted": True}))["data"]
    require(result["attributes"]["state"] in {"WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETING", "COMPLETE"}, "Apple has not confirmed submission; inspect App Store Connect before retrying.")
    print(f"Submitted {version_string} for review. Apple will release it automatically after approval.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--submit", action="store_true", help="Allow metadata writes and review submission; also requires the activation variable.")
    arguments = parser.parse_args()
    if arguments.submit:
        require(os.environ.get("APP_STORE_SUBMISSION_ENABLED") == "true", "Submission is disabled; explicit activation approval is required.")
    minimum = os.environ.get("APP_STORE_MIN_BUILD_NUMBER", "")
    require(bool(re.fullmatch(r"[1-9][0-9]*", minimum)), "Set APP_STORE_MIN_BUILD_NUMBER to the first approved future Cloud build number.")
    config = json.loads((ROOT / "release/app-store.json").read_text())
    api = AppleAPI(make_token(os.environ), writable=arguments.submit)
    submit(api, config, int(minimum))


if __name__ == "__main__":
    try:
        main()
    except (ReleaseError, ValueError, KeyError, OSError) as error:
        print(f"App Store automation stopped: {error}")
        raise SystemExit(1) from None
