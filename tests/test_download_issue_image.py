#!/usr/bin/env python3
import hashlib
import struct
import sys
import tempfile
import unittest
import zlib
from email.message import Message
from pathlib import Path
from unittest import mock
from urllib.request import Request

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import download_issue_image as downloader


def _png_chunk(kind, data):
    crc = zlib.crc32(kind + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", crc)


PNG = (
    bytes.fromhex("89504e470d0a1a0a")
    + _png_chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0))
    + _png_chunk(b"IDAT", zlib.compress(bytes(5)))
    + _png_chunk(b"IEND", b"")
)
JPEG = bytes.fromhex("ffd8ffc0000b080001000101011100ffda0008010100003f0000ffd9")
GIF = bytes.fromhex("474946383961010001000000002c00000000010001000002024401003b")


class FakeResponse:
    def __init__(self, data, content_type="image/png", content_length=None):
        self.data = data
        self.offset = 0
        self.read_calls = 0
        self.headers = {
            "Content-Type": content_type,
            "Content-Length": str(len(data) if content_length is None else content_length),
        }

    def read(self, size=-1):
        self.read_calls += 1
        if size < 0:
            size = len(self.data) - self.offset
        chunk = self.data[self.offset : self.offset + size]
        self.offset += len(chunk)
        return chunk

    def close(self):
        pass

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        self.close()


class FakeOpener:
    def __init__(self, data):
        self.response = FakeResponse(data)
        self.calls = []

    def open(self, request, timeout=None):
        self.calls.append((request.full_url, timeout))
        return self.response


class DownloadIssueImageTests(unittest.TestCase):
    def test_public_github_image_download_uses_hashed_safe_name(self):
        url = "https://user-images.githubusercontent.com/123/chart.png?download=1"
        with tempfile.TemporaryDirectory() as tmp:
            opener = FakeOpener(PNG)
            name = downloader.download_issue_image(url, tmp, opener=opener)
            target = Path(tmp) / name
            self.assertTrue(target.is_file())
            self.assertEqual(target.read_bytes(), PNG)
            self.assertIn(hashlib.sha256(url.encode()).hexdigest(), name)
            self.assertTrue(name.endswith(".png"))
            self.assertEqual(len(opener.calls), 1)
            self.assertEqual(opener.calls[0][1], downloader.REQUEST_TIMEOUT)

    def test_same_basename_different_urls_do_not_collide(self):
        urls = [
            "https://user-images.githubusercontent.com/123/chart.png",
            "https://github.com/user-attachments/assets/chart.png",
        ]
        with tempfile.TemporaryDirectory() as tmp:
            names = [
                downloader.download_issue_image(url, tmp, opener=FakeOpener(PNG))
                for url in urls
            ]
            self.assertNotEqual(names[0], names[1])
            self.assertTrue(all((Path(tmp) / name).is_file() for name in names))

    def test_rejects_encoded_dot_segments_before_network_access(self):
        class NeverOpen:
            def open(self, *_args, **_kwargs):
                raise AssertionError("traversal URL reached the network opener")

        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(
                    "https://user-images.githubusercontent.com/123/%2e%2e",
                    tmp,
                    opener=NeverOpen(),
                )
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_rejects_unapproved_host_before_network_access(self):
        class NeverOpen:
            def open(self, *_args, **_kwargs):
                raise AssertionError("unapproved URL reached the network opener")

        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(downloader.DownloadError) as raised:
                downloader.download_issue_image(
                    "https://attacker.example/payload.png?jwt=do-not-log",
                    tmp,
                    opener=NeverOpen(),
                )
            self.assertNotIn("do-not-log", str(raised.exception))
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_redirects_are_limited_to_github_attachment_hosts(self):
        class DummyResponse:
            def __init__(self):
                self.closed = False

            def close(self):
                self.closed = True

        class FakeParent:
            def __init__(self):
                self.opened = []

            def open(self, request, timeout=None):
                self.opened.append((request.full_url, timeout))
                return DummyResponse()

        handler = downloader.GitHubAttachmentRedirectHandler()
        handler.parent = FakeParent()
        request = Request("https://github.com/user-attachments/assets/image")
        response = DummyResponse()
        redirect_headers = Message()
        redirect_headers["Location"] = "https://private-user-images.githubusercontent.com/image?signature=x"
        allowed = handler._follow(request, response, redirect_headers)
        self.assertTrue(response.closed)
        self.assertIsInstance(allowed, DummyResponse)
        self.assertEqual(len(handler.parent.opened), 1)

        with self.assertRaises(downloader.DownloadError):
            redirect_headers = Message()
            redirect_headers["Location"] = "https://attacker.example/collect"
            handler._follow(request, DummyResponse(), redirect_headers)

    def test_redirect_count_is_bounded(self):
        class FakeParent:
            def open(self, request, timeout=None):
                return object()

        class DummyResponse:
            def close(self):
                pass

        handler = downloader.GitHubAttachmentRedirectHandler()
        handler.parent = FakeParent()
        request = Request("https://github.com/user-attachments/assets/image")
        headers = Message()
        headers["Location"] = "https://user-images.githubusercontent.com/123/image.png"
        for _ in range(downloader.MAX_REDIRECTS):
            handler._follow(request, DummyResponse(), headers)
        with self.assertRaises(downloader.DownloadError):
            handler._follow(request, DummyResponse(), headers)

    def test_rejects_traversal_and_malformed_urls_before_network_access(self):
        class NeverOpen:
            def open(self, *_args, **_kwargs):
                raise AssertionError("unsafe URL reached the network opener")

        urls = [
            "https://github.com/user-attachments/assets/../../other.png",
            "https://github.com/user-attachments/assets/%2e%2e/other.png",
            "https://user-images.githubusercontent.com/123/bad name.png?signature=secret",
        ]
        with tempfile.TemporaryDirectory() as tmp:
            for url in urls:
                with self.subTest(url=url), self.assertRaises(downloader.DownloadError):
                    downloader.download_issue_image(url, tmp, opener=NeverOpen())
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_existing_url_filename_is_not_overwritten_with_changed_content(self):
        url = "https://user-images.githubusercontent.com/123/chart.png"
        with tempfile.TemporaryDirectory() as tmp:
            filename = downloader.download_issue_image(url, tmp, opener=FakeOpener(PNG))
            target = Path(tmp) / filename
            changed = PNG[:19] + b"\x02" + PNG[20:]
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(url, tmp, opener=FakeOpener(changed))
            self.assertEqual(target.read_bytes(), PNG)

    def test_rejects_symlinked_destination(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            real = root / "real"
            real.mkdir()
            linked = root / "linked"
            linked.symlink_to(real, target_is_directory=True)
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(
                    "https://user-images.githubusercontent.com/123/chart.png",
                    linked / "images",
                    opener=FakeOpener(PNG),
                )
            self.assertFalse((real / "images").exists())

    def test_rejects_signature_only_and_unsupported_image_containers(self):
        invalid = [
            bytes.fromhex("ffd8ffd9"),
            bytes.fromhex("474946383961010001000000003b"),
            bytes.fromhex("00000018667479706176696600000000"),
            bytes.fromhex("424d"),
        ]
        for payload in invalid:
            with self.subTest(payload=payload):
                self.assertIsNone(downloader._raster_type(payload))
        self.assertEqual(downloader._raster_type(JPEG), "image/jpeg")
        self.assertEqual(downloader._raster_type(GIF), "image/gif")

    def test_rejects_non_image_content_and_cleans_temp_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(
                    "https://user-images.githubusercontent.com/123/page.png",
                    tmp,
                    opener=FakeOpener(b"<html>not an image</html>"),
                )
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_rejects_oversized_body(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(
            downloader, "MAX_IMAGE_BYTES", 4
        ):
            opener = FakeOpener(PNG)
            opener.response.headers.pop("Content-Length")
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(
                    "https://user-images.githubusercontent.com/123/large.png",
                    tmp,
                    opener=opener,
                )
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_rejects_oversized_content_length_before_read(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(
            downloader, "MAX_IMAGE_BYTES", 4
        ):
            opener = FakeOpener(PNG)
            response = opener.response
            response.headers["Content-Length"] = "100"
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(
                    "https://user-images.githubusercontent.com/123/large.png",
                    tmp,
                    opener=opener,
                )
            self.assertEqual(response.read_calls, 0)
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_rejects_truncated_content_length(self):
        with tempfile.TemporaryDirectory() as tmp:
            opener = FakeOpener(PNG)
            opener.response.headers["Content-Length"] = str(len(PNG) + 10)
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(
                    "https://user-images.githubusercontent.com/123/truncated.png",
                    tmp,
                    opener=opener,
                )
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_rejects_mismatched_content_type(self):
        with tempfile.TemporaryDirectory() as tmp:
            opener = FakeOpener(PNG)
            opener.response.headers["Content-Type"] = "text/html"
            with self.assertRaises(downloader.DownloadError):
                downloader.download_issue_image(
                    "https://user-images.githubusercontent.com/123/chart.png",
                    tmp,
                    opener=opener,
                )
            self.assertEqual(list(Path(tmp).iterdir()), [])


if __name__ == "__main__":
    unittest.main()
