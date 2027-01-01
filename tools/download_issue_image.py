#!/usr/bin/env python3
"""Safely fetch public GitHub issue images for the Jekyll publisher."""

import hashlib
import http.client
import os
import posixpath
import re
import sys
import tempfile
import zlib
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import unquote, urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

MAX_IMAGE_BYTES = 10 * 1024 * 1024
REQUEST_TIMEOUT = 15
MAX_REDIRECTS = 3
_REDIRECT_HOSTS = {
    "github.com",
    "user-images.githubusercontent.com",
    "private-user-images.githubusercontent.com",
}
_IMAGE_EXTENSIONS = {
    "image/png": "png",
    "image/jpeg": "jpg",
    "image/gif": "gif",
}


class DownloadError(ValueError):
    """A safe, user-facing image download failure without URL details."""


def _is_https_url(url):
    if any(char.isspace() or ord(char) < 32 for char in url):
        return False
    try:
        parsed = urlsplit(url)
        port = parsed.port
    except ValueError:
        return False
    return (
        parsed.scheme == "https"
        and parsed.hostname is not None
        and parsed.username is None
        and parsed.password is None
        and port in (None, 443)
    )


def _safe_path(path):
    decoded = unquote(path)
    if "\\" in decoded or "\x00" in decoded:
        return False
    segments = decoded.split("/")
    return all(segment not in {".", ".."} for segment in segments) and posixpath.normpath(decoded).startswith("/")


def _allowed_initial_url(url):
    if not _is_https_url(url):
        return False
    parsed = urlsplit(url)
    host = parsed.hostname.lower()
    if not _safe_path(parsed.path):
        return False
    if host == "user-images.githubusercontent.com":
        return True
    return host == "github.com" and parsed.path.startswith("/user-attachments/assets/")


def _allowed_redirect_url(url):
    if not _is_https_url(url):
        return False
    parsed = urlsplit(url)
    host = parsed.hostname.lower()
    if host not in _REDIRECT_HOSTS or not _safe_path(parsed.path):
        return False
    if host == "github.com":
        return parsed.path.startswith("/user-attachments/assets/")
    return True


class GitHubAttachmentRedirectHandler(HTTPRedirectHandler):
    """Follow bounded redirects without reading untrusted intermediate bodies."""

    def __init__(self):
        super().__init__()
        self.redirect_count = 0

    def _follow(self, request, fp, headers):
        self.redirect_count += 1
        location = headers.get("Location")
        if not location:
            fp.close()
            raise DownloadError("image redirect destination is missing")
        try:
            destination = urljoin(request.full_url, location)
        except ValueError as exc:
            fp.close()
            raise DownloadError("image redirect destination is invalid") from exc
        if self.redirect_count > MAX_REDIRECTS or not _allowed_redirect_url(destination):
            fp.close()
            raise DownloadError("image redirect destination is not allowed")
        fp.close()
        redirected = Request(
            destination,
            headers={key: value for key, value in request.headers.items() if key.lower() != "host"},
            origin_req_host=request.origin_req_host,
            unverifiable=True,
        )
        return self.parent.open(redirected, timeout=REQUEST_TIMEOUT)

    def http_error_301(self, request, fp, code, msg, headers):
        return self._follow(request, fp, headers)

    def http_error_302(self, request, fp, code, msg, headers):
        return self._follow(request, fp, headers)

    def http_error_303(self, request, fp, code, msg, headers):
        return self._follow(request, fp, headers)

    def http_error_307(self, request, fp, code, msg, headers):
        return self._follow(request, fp, headers)

    def http_error_308(self, request, fp, code, msg, headers):
        return self._follow(request, fp, headers)


def _valid_png(data):
    if len(data) < 45 or not data.startswith(bytes.fromhex("89504e470d0a1a0a")):
        return False
    offset = 8
    saw_header = False
    saw_data = False
    saw_end = False
    compressed_data = bytearray()
    width = height = bit_depth = color_type = 0
    while offset + 12 <= len(data):
        length = int.from_bytes(data[offset : offset + 4], "big")
        chunk_type = data[offset + 4 : offset + 8]
        chunk_end = offset + 12 + length
        if chunk_end > len(data):
            return False
        chunk_data = data[offset + 8 : offset + 8 + length]
        expected_crc = int.from_bytes(data[offset + 8 + length : chunk_end], "big")
        actual_crc = zlib.crc32(chunk_type + chunk_data) & 0xFFFFFFFF
        if expected_crc != actual_crc:
            return False
        if not saw_header:
            if chunk_type != b"IHDR" or length != 13:
                return False
            width = int.from_bytes(chunk_data[:4], "big")
            height = int.from_bytes(chunk_data[4:8], "big")
            bit_depth = chunk_data[8]
            color_type = chunk_data[9]
            if not (0 < width <= 10000 and 0 < height <= 10000 and width * height <= 16_000_000):
                return False
            saw_header = True
        elif chunk_type == b"IDAT":
            saw_data = True
            compressed_data.extend(chunk_data)
            if len(compressed_data) > MAX_IMAGE_BYTES:
                return False
        elif chunk_type == b"IEND":
            if length != 0 or not saw_data or chunk_end != len(data):
                return False
            saw_end = True
            break
        offset = chunk_end
    if not (saw_header and saw_data and saw_end):
        return False
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color_type)
    allowed_depths = {0: {1, 2, 4, 8, 16}, 2: {8, 16}, 3: {1, 2, 4, 8}, 4: {8, 16}, 6: {8, 16}}
    if channels is None or bit_depth not in allowed_depths[color_type]:
        return False
    expected_size = height * ((width * channels * bit_depth + 7) // 8 + 1)
    if expected_size > 64 * 1024 * 1024:
        return False
    try:
        decompressor = zlib.decompressobj()
        decoded = decompressor.decompress(compressed_data, expected_size + 1)
        if len(decoded) != expected_size or not decompressor.eof or decompressor.unused_data:
            return False
    except zlib.error:
        return False
    row_size = (width * channels * bit_depth + 7) // 8 + 1
    return all(decoded[row * row_size] <= 4 for row in range(height))


def _valid_jpeg(data):
    if len(data) < 16 or not data.startswith(bytes.fromhex("ffd8")) or not data.endswith(bytes.fromhex("ffd9")):
        return False
    offset = 2
    saw_frame = False
    while offset < len(data) - 2:
        if data[offset] != 0xFF:
            return False
        while offset < len(data) and data[offset] == 0xFF:
            offset += 1
        if offset >= len(data):
            return False
        marker = data[offset]
        offset += 1
        if marker in {0xD8, 0x01} or 0xD0 <= marker <= 0xD7:
            continue
        if offset + 2 > len(data):
            return False
        segment_length = int.from_bytes(data[offset : offset + 2], "big")
        segment_end = offset + segment_length
        if segment_length < 2 or segment_end > len(data):
            return False
        if marker in {0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF}:
            if segment_length < 8:
                return False
            height = int.from_bytes(data[offset + 3 : offset + 5], "big")
            width = int.from_bytes(data[offset + 5 : offset + 7], "big")
            if not (0 < width <= 10000 and 0 < height <= 10000 and width * height <= 16_000_000):
                return False
            saw_frame = True
        if marker == 0xDA:
            return saw_frame and segment_end < len(data) - 2
        offset = segment_end
    return False


def _valid_gif(data):
    if len(data) < 14 or data[:6] not in (b"GIF87a", b"GIF89a") or data[-1:] != b";":
        return False
    width = int.from_bytes(data[6:8], "little")
    height = int.from_bytes(data[8:10], "little")
    if not (0 < width * height <= 16_000_000):
        return False
    packed = data[10]
    offset = 13 + (3 * (2 << (packed & 7)) if packed & 0x80 else 0)
    saw_image = False
    while offset < len(data):
        block = data[offset]
        offset += 1
        if block == 0x3B:
            return saw_image and offset == len(data)
        if block == 0x21:
            if offset >= len(data):
                return False
            offset += 1
        elif block == 0x2C:
            if offset + 9 > len(data):
                return False
            image_width = int.from_bytes(data[offset + 4 : offset + 6], "little")
            image_height = int.from_bytes(data[offset + 6 : offset + 8], "little")
            image_flags = data[offset + 8]
            offset += 9
            if not (image_width and image_height):
                return False
            if image_flags & 0x80:
                offset += 3 * (2 << (image_flags & 7))
            if offset >= len(data) - 1 or not 2 <= data[offset] <= 8:
                return False
            offset += 1
            saw_image = True
        else:
            return False
        while offset < len(data):
            size = data[offset]
            offset += 1
            if size == 0:
                break
            offset += size
            if offset > len(data) - 1:
                return False
    return False


def _raster_type(data):
    if _valid_png(data):
        return "image/png"
    if _valid_jpeg(data):
        return "image/jpeg"
    if _valid_gif(data):
        return "image/gif"
    return None


def _read_bounded(response):
    content_length = response.headers.get("Content-Length")
    if content_length:
        try:
            content_length_value = int(content_length)
        except ValueError:
            content_length_value = None
        if content_length_value is not None and content_length_value > MAX_IMAGE_BYTES:
            raise DownloadError("image exceeds the size limit")

    chunks = []
    total = 0
    while total <= MAX_IMAGE_BYTES:
        chunk = response.read(min(64 * 1024, MAX_IMAGE_BYTES + 1 - total))
        if not chunk:
            break
        total += len(chunk)
        if total > MAX_IMAGE_BYTES:
            raise DownloadError("image exceeds the size limit")
        chunks.append(chunk)
    if content_length:
        try:
            content_length_value = int(content_length)
        except ValueError:
            content_length_value = None
        if content_length_value is not None and content_length_value != total:
            raise DownloadError("image response was incomplete")
    return b"".join(chunks)


def _image_basename(url):
    raw_name = urlsplit(url).path.rsplit("/", 1)[-1]
    if not raw_name or raw_name in {".", ".."}:
        raw_name = "image"
    raw_base = raw_name.rsplit(".", 1)[0] if "." in raw_name else raw_name
    safe_base = re.sub(r"[^A-Za-z0-9_-]+", "-", raw_base).strip("-")[:48]
    safe_base = safe_base or "image"
    if safe_base.startswith(("_", ".")):
        safe_base = f"image-{safe_base.lstrip('_.')}"
    return safe_base


def _reject_symlink_components(path):
    absolute = Path(path).absolute()
    current = Path(absolute.anchor)
    for part in absolute.parts[1:]:
        current = current / part
        if current.is_symlink():
            raise DownloadError("image destination contains a symlink")


def download_issue_image(url, output_dir, opener=None):
    """Download one allowed GitHub image, validate it, and return its filename."""
    if not _allowed_initial_url(url):
        raise DownloadError("unsupported image URL host or path")

    request = Request(
        url,
        headers={
            "Accept": "image/*",
            "User-Agent": "locus313-issue-image-publisher/1.0",
        },
    )
    if opener is None:
        opener = build_opener(GitHubAttachmentRedirectHandler())

    try:
        with opener.open(request, timeout=REQUEST_TIMEOUT) as response:
            data = _read_bounded(response)
            image_type = _raster_type(data)
            if image_type not in _IMAGE_EXTENSIONS:
                raise DownloadError("downloaded content is not a supported raster image")
            declared_type = response.headers.get("Content-Type")
            if declared_type:
                declared_type = declared_type.split(";", 1)[0].strip().lower()
                if declared_type not in (image_type, "application/octet-stream", "binary/octet-stream"):
                    raise DownloadError("image response type does not match its content")
    except DownloadError:
        raise
    except (HTTPError, URLError, TimeoutError, OSError, http.client.HTTPException, ValueError) as exc:
        raise DownloadError("image request failed") from exc

    image_hash = hashlib.sha256(url.encode("utf-8")).hexdigest()
    filename = f"{_image_basename(url)}-{image_hash}.{_IMAGE_EXTENSIONS[image_type]}"
    destination = Path(output_dir)
    try:
        _reject_symlink_components(destination)
        destination.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise DownloadError("could not prepare local image directory") from exc
    target = destination / filename
    temp_fd, temp_path = tempfile.mkstemp(prefix=".issue-image-", dir=destination)
    try:
        with os.fdopen(temp_fd, "wb") as image_file:
            image_file.write(data)
        try:
            os.link(temp_path, target)
        except FileExistsError:
            if target.is_symlink() or not target.is_file() or target.read_bytes() != data:
                raise DownloadError("refusing to replace an existing image")
        os.unlink(temp_path)
    except DownloadError:
        try:
            os.unlink(temp_path)
        except OSError:
            pass
        raise
    except OSError as exc:
        try:
            os.unlink(temp_path)
        except OSError:
            pass
        raise DownloadError("could not store local image") from exc
    return filename


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 2:
        print("Usage: download_issue_image.py URL OUTPUT_DIRECTORY", file=sys.stderr)
        return 2
    try:
        filename = download_issue_image(argv[0], argv[1])
    except DownloadError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    print(filename)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
