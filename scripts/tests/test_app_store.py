import base64
from copy import deepcopy
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app_store
from stamp_app_store_version import stamp


CONFIG = {
    "app_id": "app",
    "ci_product_id": "product",
    "workflow_name": "Default",
    "version_prefix": "0.4",
    "whats_new": "- Small bug fixes",
    "localized_whats_new": {},
}


def version(number="0.4.0", state="READY_FOR_DISTRIBUTION", build_id="old-build"):
    return app_store.resource("appStoreVersions", number, {
        "versionString": number,
        "appVersionState": state,
        "releaseType": "AFTER_APPROVAL",
    }, {"build": ("builds", build_id)})


class AppleTransport:
    """An in-memory HTTP boundary; the real API client handles every request."""

    def __init__(self):
        self.versions = [version()]
        self.reviews = []
        self.items = []
        self.writes = []
        self.number = 23
        self.numbers = None
        self.run_overrides = {}
        self.build_overrides = {}
        self.cloud_lists_upload = True
        self.has_upload = True
        self.branch = "main"
        self.workflow = "Default"
        self.fail_after = None
        self.declaration_state = None
        self.localizations = [app_store.resource("appStoreVersionLocalizations", "en", {
            "locale": "en-US",
            "description": "Existing app description",
            "supportUrl": "https://example.com/support",
        })]

    def open(self, request, timeout):
        path = urlsplit(request.full_url).path
        query = parse_qs(urlsplit(request.full_url).query)
        if path.endswith("/items"):
            assert query.get("include") == ["appStoreVersion"], "JSON:API needs the included relationship for item ownership checks."
        method = request.get_method()
        if method == "GET":
            response = self.get(path, query)
        else:
            data = json.loads(request.data)["data"]
            self.writes.append((method, path, data))
            response = self.write(method, path, data)
            if path == self.fail_after:
                self.fail_after = None
                raise OSError("Response lost after Apple accepted the request.")
        return io.BytesIO(json.dumps(response).encode())

    def get(self, path, query):
        if path.endswith("/appStoreVersions"):
            return {"data": self.versions}
        if path.endswith("/reviewSubmissions"):
            return {"data": self.reviews}
        if path.endswith("/items"):
            return {"data": self.items}
        if path.endswith("/appStoreVersionLocalizations"):
            return {"data": self.localizations}
        if path.endswith("/buildRuns"):
            runs = [app_store.resource("ciBuildRuns", f"run-{number}", {
                "number": number,
                "sourceCommit": {"commitSha": "a" * 40},
                "isPullRequestBuild": False,
                "executionProgress": "COMPLETE",
                "completionStatus": "SUCCEEDED",
                **self.run_overrides,
            }, {"workflow": ("ciWorkflows", "workflow"), "sourceBranchOrTag": ("scmGitReferences", "branch")}) for number in (self.numbers or [self.number])]
            return {"data": runs}
        if path.startswith("/v1/ciWorkflows/"):
            return {"data": app_store.resource("ciWorkflows", "workflow", {"name": self.workflow})}
        if path.startswith("/v1/scmGitReferences/"):
            return {"data": app_store.resource("scmGitReferences", "branch", {"name": self.branch, "kind": "BRANCH"})}
        if path == "/v1/builds":
            assert query["filter[app]"] == [CONFIG["app_id"]]
            assert query["filter[preReleaseVersion.platform]"] == ["IOS"]
            assert query["include"] == ["preReleaseVersion,appEncryptionDeclaration"]
            if self.cloud_lists_upload:
                number = int(query["filter[id]"][0].removeprefix("build-"))
            else:
                number = int(query["filter[version]"][0])
                assert query["filter[preReleaseVersion.version]"] == [f"0.4.{number}"]
            return self.upload(number)
        if path.startswith("/v1/ciBuildRuns/") and path.endswith("/relationships/builds"):
            if not self.cloud_lists_upload:
                return {"data": []}
            number = int(path.split("/")[-3].removeprefix("run-"))
            return {"data": [app_store.resource("builds", f"build-{number}")]}
        raise AssertionError(f"Unexpected GET {path}")

    def upload(self, number):
        if not self.has_upload:
            return {"data": []}
        build = app_store.resource("builds", f"build-{number}", {
            "version": str(number),
            "processingState": "VALID",
            "buildAudienceType": "APP_STORE_ELIGIBLE",
            "expired": False,
            "usesNonExemptEncryption": False,
            **self.build_overrides,
        }, {"preReleaseVersion": ("preReleaseVersions", "train")})
        train = app_store.resource("preReleaseVersions", "train", {"version": f"0.4.{number}", "platform": "IOS"})
        included = [train]
        if self.declaration_state:
            build["relationships"]["appEncryptionDeclaration"] = {"data": {"type": "appEncryptionDeclarations", "id": "export"}}
            included.append(app_store.resource("appEncryptionDeclarations", "export", {"appEncryptionDeclarationState": self.declaration_state}))
        return {"data": [build], "included": included}

    def write(self, method, path, data):
        if path == "/v1/appStoreVersions":
            created = deepcopy(data)
            created["id"] = "draft"
            created["attributes"]["appVersionState"] = "PREPARE_FOR_SUBMISSION"
            self.versions.append(created)
            return {"data": created}
        if path == "/v1/reviewSubmissions":
            created = app_store.resource("reviewSubmissions", "review", {"platform": "IOS", "state": "READY_FOR_REVIEW"})
            self.reviews.append(created)
            return {"data": created}
        if path == "/v1/reviewSubmissionItems":
            self.items.append(data)
            return {"data": data}
        if path == "/v1/reviewSubmissions/review":
            self.reviews[0]["attributes"]["state"] = "WAITING_FOR_REVIEW"
            self.versions[-1]["attributes"]["appVersionState"] = "WAITING_FOR_REVIEW"
            return {"data": self.reviews[0]}
        if method == "PATCH" and path.startswith(("/v1/appStoreVersionLocalizations/", "/v1/appStoreVersions/")):
            return {"data": data}
        raise AssertionError(f"Unexpected {method} {path}")


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        self.transport = AppleTransport()
        self.api = app_store.AppleAPI("test-token", writable=True)
        self.api.opener = self.transport
        self.archived = patch.object(app_store, "read_archived_config", return_value=deepcopy(CONFIG))
        self.config_reader = self.archived.start()
        self.addCleanup(self.archived.stop)

    def run_release(self):
        with patch("builtins.print"):
            app_store.submit(self.api, CONFIG, 23)

    def test_submits_exact_build_notes_and_automatic_release(self):
        self.run_release()
        writes = self.transport.writes
        created = next(data for method, path, data in writes if path == "/v1/appStoreVersions")
        self.assertEqual(created["attributes"]["versionString"], "0.4.23")
        self.assertEqual(created["attributes"]["releaseType"], "AFTER_APPROVAL")
        self.assertEqual(created["relationships"]["build"]["data"]["id"], "build-23")
        notes = next(data for method, path, data in writes if path == "/v1/appStoreVersionLocalizations/en")
        self.assertEqual(notes["attributes"], {"whatsNew": "- Small bug fixes"})
        self.assertEqual(writes[-1][2]["attributes"], {"submitted": True})
        self.assertEqual(writes[-1][1], "/v1/reviewSubmissions/review")
        self.config_reader.assert_called_once_with("a" * 40)

    def test_existing_review_is_untouched_and_repeated_run_does_not_duplicate(self):
        self.run_release()
        writes = deepcopy(self.transport.writes)
        self.run_release()
        self.assertEqual(self.transport.writes, writes)

    def test_initial_review_build_one_is_untouched(self):
        self.transport.versions = [version(state="WAITING_FOR_REVIEW", build_id="1")]
        self.run_release()
        self.assertEqual(self.transport.writes, [])
        self.config_reader.assert_not_called()

    def test_read_only_does_not_write(self):
        self.api.writable = False
        self.run_release()
        self.assertEqual(self.transport.writes, [])

    def test_read_only_client_blocks_all_mutation_methods(self):
        self.api.writable = False
        for method in ("POST", "PATCH", "DELETE"):
            with self.subTest(method=method), self.assertRaisesRegex(app_store.ReleaseError, "Read-only"):
                self.api.request(method, "/v1/appStoreVersions", data={})

    def test_archive_before_activation_is_ignored(self):
        self.transport.number = 22
        self.run_release()
        self.assertEqual(self.transport.writes, [])

    def test_pull_request_branch_workflow_and_failed_runs_are_ignored(self):
        cases = [
            ("run_overrides", {"isPullRequestBuild": True}),
            ("run_overrides", {"executionProgress": "RUNNING"}),
            ("run_overrides", {"completionStatus": "FAILED"}),
            ("branch", "feature"),
            ("workflow", "Other"),
        ]
        for field, value in cases:
            with self.subTest(field=field, value=value):
                setattr(self.transport, field, value)
                self.run_release()
                self.assertEqual(self.transport.writes, [])
                setattr(self.transport, field, {} if field == "run_overrides" else ("main" if field == "branch" else "Default"))

    def test_bad_audience_expiration_processing_and_compliance_fail_before_writes(self):
        cases = [
            {"buildAudienceType": "INTERNAL_ONLY"},
            {"expired": True},
            {"processingState": "INVALID"},
            {"usesNonExemptEncryption": None},
            {"usesNonExemptEncryption": True},
            {"version": "1"},
        ]
        for overrides in cases:
            with self.subTest(overrides=overrides):
                self.transport.build_overrides = overrides
                with self.assertRaises(app_store.ReleaseError):
                    self.run_release()
                self.assertEqual(self.transport.writes, [])

    def test_processing_build_is_deferred(self):
        self.transport.build_overrides = {"processingState": "PROCESSING"}
        self.run_release()
        self.assertEqual(self.transport.writes, [])

    def test_finds_processed_upload_when_xcode_cloud_has_no_linked_build(self):
        self.transport.number = 118
        self.transport.cloud_lists_upload = False
        self.run_release()
        self.assertEqual(self.transport.versions[-1]["attributes"]["versionString"], "0.4.118")
        self.assertEqual(app_store.relationship(self.transport.versions[-1], "build")["id"], "build-118")
        self.assertEqual(self.transport.reviews[0]["attributes"]["state"], "WAITING_FOR_REVIEW")

    def test_missing_upload_is_deferred(self):
        self.transport.cloud_lists_upload = False
        self.transport.has_upload = False
        self.run_release()
        self.assertEqual(self.transport.writes, [])

    def test_build_lookup_cannot_replace_a_cloud_linked_upload(self):
        response = self.transport.upload(23)
        response["data"][0]["id"] = "unlinked-upload"
        with patch.object(self.transport, "upload", return_value=response):
            with self.assertRaisesRegex(app_store.ReleaseError, "different upload"):
                self.run_release()
        self.assertEqual(self.transport.writes, [])

    def test_non_exempt_encryption_requires_actual_approved_declaration(self):
        self.transport.build_overrides = {"usesNonExemptEncryption": True}
        self.transport.declaration_state = "IN_REVIEW"
        with self.assertRaisesRegex(app_store.ReleaseError, "approved export"):
            self.run_release()
        self.assertEqual(self.transport.writes, [])
        self.transport.declaration_state = "APPROVED"
        self.run_release()
        self.assertEqual(self.transport.reviews[0]["attributes"]["state"], "WAITING_FOR_REVIEW")

    def test_all_localized_metadata_is_validated_before_writing_any_notes(self):
        self.transport.localizations.append(app_store.resource("appStoreVersionLocalizations", "fr", {"locale": "fr-FR"}))
        with self.assertRaisesRegex(app_store.ReleaseError, "fr-FR"):
            self.run_release()
        self.assertFalse(any(path.startswith("/v1/appStoreVersionLocalizations/") for method, path, data in self.transport.writes))

    def test_released_archive_is_not_resubmitted(self):
        self.transport.versions = [version("0.4.23")]
        self.run_release()
        self.assertEqual(self.transport.writes, [])

    def test_unrelated_or_rejected_draft_is_untouched(self):
        for draft in [version("0.4.23", "PREPARE_FOR_SUBMISSION", "other"), version("0.4.23", "REJECTED")]:
            with self.subTest(draft=draft):
                self.transport.versions = [draft]
                with self.assertRaises(app_store.ReleaseError):
                    self.run_release()
                self.assertEqual(self.transport.writes, [])

    def test_resume_when_response_is_lost_after_creation_or_submission(self):
        for failure in ("/v1/appStoreVersions", "/v1/reviewSubmissions", "/v1/reviewSubmissionItems", "/v1/reviewSubmissions/review"):
            with self.subTest(failure=failure):
                self.transport = AppleTransport()
                self.api.opener = self.transport
                self.transport.fail_after = failure
                with self.assertRaises(OSError):
                    self.run_release()
                self.run_release()
                self.assertEqual(sum(path == "/v1/appStoreVersions" for method, path, data in self.transport.writes), 1)
                self.assertEqual(sum(path == "/v1/reviewSubmissionItems" for method, path, data in self.transport.writes), 1)
                self.assertEqual(self.transport.reviews[0]["attributes"]["state"], "WAITING_FOR_REVIEW")

    def test_partial_draft_resumes_even_when_a_newer_main_build_arrives(self):
        self.transport.fail_after = "/v1/appStoreVersions"
        with self.assertRaises(OSError):
            self.run_release()
        self.transport.numbers = [24, 23]
        self.run_release()
        self.assertEqual(self.transport.versions[-1]["attributes"]["versionString"], "0.4.23")
        self.assertEqual(sum(path == "/v1/appStoreVersions" for method, path, data in self.transport.writes), 1)
        self.transport.versions[-1]["attributes"]["appVersionState"] = "READY_FOR_DISTRIBUTION"
        self.transport.reviews[0]["attributes"]["state"] = "COMPLETE"
        self.transport.items = []
        self.run_release()
        self.assertEqual(self.transport.versions[-1]["attributes"]["versionString"], "0.4.24")

    def test_latest_waiting_main_build_is_selected_after_review_finishes(self):
        self.transport.numbers = [25, 24, 23]
        self.run_release()
        self.assertEqual(self.transport.versions[-1]["attributes"]["versionString"], "0.4.25")

    def test_custom_notes_come_from_archived_commit(self):
        archived = self.config_reader.return_value
        archived["whats_new"] = "- Added a document reader"
        archived["localized_whats_new"] = {"en-US": "- Open documents directly"}
        self.run_release()
        notes = next(data for method, path, data in self.transport.writes if path == "/v1/appStoreVersionLocalizations/en")
        self.assertEqual(notes["attributes"]["whatsNew"], "- Open documents directly")

    def test_missing_inherited_metadata_never_submits(self):
        self.transport.localizations = []
        with self.assertRaisesRegex(app_store.ReleaseError, "metadata"):
            self.run_release()
        self.assertFalse(any(path.startswith("/v1/review") for method, path, data in self.transport.writes))

    def test_unrelated_review_items_are_not_submitted(self):
        self.transport.reviews = [app_store.resource("reviewSubmissions", "review", {"state": "READY_FOR_REVIEW"})]
        self.transport.items = [app_store.resource("reviewSubmissionItems", "other", relationships={"appStoreVersion": ("appStoreVersions", "other")})]
        with self.assertRaisesRegex(app_store.ReleaseError, "other items"):
            self.run_release()
        self.assertEqual(self.transport.writes, [])

    def test_item_added_concurrently_cannot_be_submitted(self):
        original = self.transport.get
        def changed(path, query):
            response = original(path, query)
            if path.endswith("/items"):
                response["data"] = response["data"] + [app_store.resource("reviewSubmissionItems", "unrelated")]
            return response
        with patch.object(self.transport, "get", side_effect=changed):
            with self.assertRaisesRegex(app_store.ReleaseError, "unrelated content"):
                self.run_release()
        self.assertFalse(any(data.get("attributes", {}).get("submitted") for method, path, data in self.transport.writes))


class BoundaryTests(unittest.TestCase):
    def test_submission_cli_requires_activation_before_credentials(self):
        with patch.dict(os.environ, {}, clear=True), patch.object(sys, "argv", ["app_store.py", "--submit"]):
            with self.assertRaisesRegex(app_store.ReleaseError, "disabled"):
                app_store.main()

    def test_token_does_not_follow_external_links(self):
        api = app_store.AppleAPI("token")
        for path in ("https://example.com/v1/apps", "http://api.appstoreconnect.apple.com/v1/apps"):
            with self.subTest(path=path):
                with self.assertRaisesRegex(app_store.ReleaseError, "Untrusted"):
                    api.request("GET", path)

    def test_redirect_is_blocked(self):
        with self.assertRaisesRegex(app_store.ReleaseError, "not forwarded"):
            app_store.NoRedirect().redirect_request(None, None, 302, "Found", {}, "https://example.com")

    def test_apple_required_metadata_error_is_actionable_without_token(self):
        api = app_store.AppleAPI("private-fixture-token", writable=True)
        error_body = {"errors": [{"code": "ENTITY_ERROR.REQUIRED", "detail": "Missing required screenshot."}]}
        error = HTTPError("https://api.appstoreconnect.apple.com/v1/reviewSubmissions/review", 409, "Conflict", {}, io.BytesIO(json.dumps(error_body).encode()))
        with patch.object(api.opener, "open", side_effect=error):
            with self.assertRaisesRegex(app_store.ReleaseError, "Missing required screenshot") as raised:
                api.request("PATCH", "/v1/reviewSubmissions/review", data={})
        self.assertNotIn("private-fixture-token", str(raised.exception))

    def test_jwt_signature_verifies_with_openssl(self):
        scratch = app_store.ROOT / "runs/app-store-automation"
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as directory:
            root = Path(directory)
            key = subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256"], check=True, capture_output=True).stdout
            key_path = root / "key.pem"
            key_path.write_bytes(key)
            public_key = subprocess.run(["openssl", "pkey", "-in", str(key_path), "-pubout"], check=True, capture_output=True).stdout
            (root / "public.pem").write_bytes(public_key)
            token = app_store.make_token({"ASC_KEY_ID": "test", "ASC_ISSUER_ID": "issuer", "ASC_PRIVATE_KEY": key.decode()})
            header, payload, encoded_signature = token.split(".")
            raw = base64.urlsafe_b64decode(encoded_signature + "==")
            integers = []
            for integer in (raw[:32], raw[32:]):
                value = integer.lstrip(b"\x00")
                if value[0] & 0x80:
                    value = b"\x00" + value
                integers.append(b"\x02" + bytes([len(value)]) + value)
            der = b"".join(integers)
            (root / "signature.der").write_bytes(b"\x30" + bytes([len(der)]) + der)
            result = subprocess.run(["openssl", "dgst", "-sha256", "-verify", str(root / "public.pem"), "-signature", str(root / "signature.der")], input=f"{header}.{payload}".encode(), capture_output=True)
            self.assertEqual(result.returncode, 0)
            claims = json.loads(base64.urlsafe_b64decode(payload + "=="))
            self.assertEqual(claims["aud"], "appstoreconnect-v1")
            self.assertLessEqual(claims["exp"] - claims["iat"], 1200)

    def test_stamp_changes_app_and_both_extension_configurations_and_is_gated(self):
        with tempfile.TemporaryDirectory(dir=app_store.ROOT / "runs/app-store-automation") as directory:
            root = Path(directory)
            (root / "jaz.xcodeproj").mkdir()
            (root / "release").mkdir()
            (root / "release/app-store.json").write_text(json.dumps(CONFIG))
            original = (app_store.ROOT / "jaz.xcodeproj/project.pbxproj").read_text()
            project = root / "jaz.xcodeproj/project.pbxproj"
            project.write_text(original)
            environment = {"APP_STORE_ARCHIVE_ENABLED": "true", "CI_BRANCH": "main", "CI_WORKFLOW": "Default", "CI_BUILD_NUMBER": "23"}
            with patch("builtins.print"):
                stamp(root, {})
                self.assertEqual(project.read_text(), original)
                stamp(root, {**environment, "CI_BRANCH": "feature"})
                self.assertEqual(project.read_text(), original)
                stamp(root, environment)
            self.assertEqual(project.read_text().count("MARKETING_VERSION = 0.4.23;"), 6)
            self.assertEqual(project.read_text().count("CURRENT_PROJECT_VERSION = 23;"), 6)
            with self.assertRaises(ValueError):
                stamp(root, {**environment, "CI_PULL_REQUEST_NUMBER": "1"})
            with self.assertRaises(ValueError):
                stamp(root, {**environment, "CI_BUILD_NUMBER": "23; injected"})


if __name__ == "__main__":
    unittest.main()
