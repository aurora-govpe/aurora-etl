"""
Helper Local-First para conectar ao Garage (S3) via túnel SSH automático no Windows/Linux.
Zero dependências externas (usa apenas biblioteca padrão do Python + SigV4).
"""

from __future__ import annotations

import atexit
import contextlib
import datetime as _dt
import email.utils as _email_utils
import hashlib
import hmac
import os
import pathlib
import re
import socket
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import warnings
import xml.etree.ElementTree as _ET
from typing import Iterable, Optional

_GARAGE_ENV_LOADED = False


def _load_renviron_if_needed() -> None:
    global _GARAGE_ENV_LOADED
    if _GARAGE_ENV_LOADED:
        return
    _GARAGE_ENV_LOADED = True

    needed = ("AWS_AURORA_KEY_ID", "AWS_AURORA_ACCESS_KEY", "GARAGE_SSH_HOST")
    if all(os.environ.get(k) for k in needed):
        return

    home = pathlib.Path.home()
    candidates = [
        pathlib.Path(".Renviron"),
        home / ".Renviron",
        home / "Documents" / ".Renviron",
    ]
    for p in candidates:
        if not p.is_file():
            continue
        try:
            for raw_line in p.read_text(encoding="utf-8", errors="replace").splitlines():
                line = raw_line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                k = k.strip()
                v = v.strip().strip('"').strip("'")
                if k and k not in os.environ:
                    os.environ[k] = v
        except OSError:
            pass


def garage_port_open(port: int = 3900, host: str = "127.0.0.1") -> bool:
    try:
        with socket.create_connection((host, port), timeout=1.0):
            return True
    except OSError:
        return False


@contextlib.contextmanager
def with_garage_tunnel(
    ssh_host: Optional[str] = None,
    local_port: int = 3900,
    remote_port: int = 3900,
    timeout_sec: float = 8.0,
    allow_offline: bool = True,
):
    _load_renviron_if_needed()
    host = ssh_host if ssh_host is not None else os.environ.get("GARAGE_SSH_HOST", "")
    proc: Optional[subprocess.Popen] = None

    if not garage_port_open(local_port):
        if not host:
            msg = "GARAGE_SSH_HOST não definido no .Renviron (ex.: usuario@10.238.113.49)."
            if allow_offline:
                warnings.warn(f"{msg} Executando em modo local/offline sem sincronização com o Garage.")
                yield False
                return
            raise RuntimeError(msg)

        try:
            proc = subprocess.Popen(
                [
                    "ssh",
                    "-N",
                    "-o",
                    "ExitOnForwardFailure=yes",
                    "-o",
                    "BatchMode=yes",
                    "-L",
                    f"{local_port}:127.0.0.1:{remote_port}",
                    host,
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            deadline = time.monotonic() + timeout_sec
            while not garage_port_open(local_port):
                if proc.poll() is not None:
                    err = (proc.stderr.read() or b"").decode("utf-8", errors="replace").strip()
                    raise RuntimeError(f"Túnel SSH falhou ao iniciar:\n{err}")
                if time.monotonic() > deadline:
                    raise TimeoutError(f"Timeout aguardando túnel SSH na porta {local_port}")
                time.sleep(0.15)
        except Exception as exc:
            if proc is not None and proc.poll() is None:
                proc.kill()
                proc.wait(timeout=2)
            if allow_offline:
                warnings.warn(f"Garage indisponível ({exc}). Executando em modo local/offline.")
                yield False
                return
            raise

    try:
        yield True
    finally:
        if proc is not None and proc.poll() is None:
            proc.kill()
            proc.wait(timeout=2)


def _sign(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def _get_signature_key(secret_key: str, date_stamp: str, region: str, service: str) -> bytes:
    k_date = _sign(("AWS4" + secret_key).encode("utf-8"), date_stamp)
    k_region = _sign(k_date, region)
    k_service = _sign(k_region, service)
    return _sign(k_service, "aws4_request")


class GarageS3Client:
    def __init__(self, local_port: int = 3900, region: str = "garage"):
        _load_renviron_if_needed()
        self.access_key = os.environ.get("AWS_AURORA_KEY_ID", "")
        self.secret_key = os.environ.get("AWS_AURORA_ACCESS_KEY", "")
        if not self.access_key or not self.secret_key:
            raise RuntimeError("AWS_AURORA_KEY_ID / AWS_AURORA_ACCESS_KEY não encontradas no ambiente.")
        self.host = f"127.0.0.1:{local_port}"
        self.endpoint = f"http://{self.host}"
        self.region = region

    def _request(
        self,
        method: str,
        bucket: str,
        key: str = "",
        query: Optional[dict] = None,
        body: bytes = b"",
        timeout: float = 120.0,
    ):
        now = _dt.datetime.now(_dt.timezone.utc)
        amz_date = now.strftime("%Y%m%dT%H%M%SZ")
        date_stamp = now.strftime("%Y%m%d")

        clean_key = key.lstrip("/")
        encoded_key = urllib.parse.quote(clean_key, safe="/~-._")
        canonical_uri = f"/{bucket}/{encoded_key}" if clean_key else f"/{bucket}"

        canonical_query = ""
        if query:
            parts = []
            for qk in sorted(query.keys()):
                qv = query[qk]
                if qv is None:
                    parts.append(f"{urllib.parse.quote(str(qk), safe='')}=")
                else:
                    parts.append(
                        f"{urllib.parse.quote(str(qk), safe='')}={urllib.parse.quote(str(qv), safe='')}"
                    )
            canonical_query = "&".join(parts)

        payload_hash = hashlib.sha256(body).hexdigest()
        canonical_headers = (
            f"host:{self.host}\n"
            f"x-amz-content-sha256:{payload_hash}\n"
            f"x-amz-date:{amz_date}\n"
        )
        signed_headers = "host;x-amz-content-sha256;x-amz-date"
        canonical_request = "\n".join(
            [method, canonical_uri, canonical_query, canonical_headers, signed_headers, payload_hash]
        )

        scope = f"{date_stamp}/{self.region}/s3/aws4_request"
        string_to_sign = "\n".join(
            [
                "AWS4-HMAC-SHA256",
                amz_date,
                scope,
                hashlib.sha256(canonical_request.encode("utf-8")).hexdigest(),
            ]
        )
        signing_key = _get_signature_key(self.secret_key, date_stamp, self.region, "s3")
        signature = hmac.new(signing_key, string_to_sign.encode("utf-8"), hashlib.sha256).hexdigest()

        auth_header = (
            f"AWS4-HMAC-SHA256 Credential={self.access_key}/{scope}, "
            f"SignedHeaders={signed_headers}, Signature={signature}"
        )

        url = f"{self.endpoint}{canonical_uri}"
        if canonical_query:
            url = f"{url}?{canonical_query}"

        req = urllib.request.Request(
            url,
            data=body if method in ("PUT", "POST") else None,
            method=method,
            headers={
                "Host": self.host,
                "x-amz-content-sha256": payload_hash,
                "x-amz-date": amz_date,
                "Authorization": auth_header,
            },
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, dict(resp.headers), resp.read()

    def head_object(self, key: str, bucket: str = "dados") -> dict:
        try:
            _, headers, _ = self._request("HEAD", bucket=bucket, key=key, timeout=15.0)
            lm_raw = headers.get("Last-Modified") or headers.get("last-modified")
            lm_ts = None
            if lm_raw:
                dt = _email_utils.parsedate_to_datetime(lm_raw)
                if dt.tzinfo is None:
                    dt = dt.replace(tzinfo=_dt.timezone.utc)
                lm_ts = dt.timestamp()
            size_raw = headers.get("Content-Length") or headers.get("content-length")
            etag = headers.get("ETag") or headers.get("etag")
            return {
                "exists": True,
                "last_modified_ts": lm_ts,
                "size": int(size_raw) if size_raw is not None else None,
                "etag": etag,
            }
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                return {"exists": False, "last_modified_ts": None, "size": None, "etag": None}
            raise

    def get_file(self, key: str, local_path: str | pathlib.Path, bucket: str = "dados") -> pathlib.Path:
        dest = pathlib.Path(local_path)
        dest.parent.mkdir(parents=True, exist_ok=True)
        _, _, data = self._request("GET", bucket=bucket, key=key, timeout=300.0)
        dest.write_bytes(data)
        return dest

    def put_file(
        self,
        local_path: str | pathlib.Path,
        key: str,
        bucket: str = "dados",
        part_mb: int = 32,
    ) -> str:
        src = pathlib.Path(local_path)
        fsize = src.stat().st_size
        if fsize <= 50 * 1024 * 1024:
            self._request("PUT", bucket=bucket, key=key, body=src.read_bytes(), timeout=300.0)
            return key

        # Multipart upload (> 50 MB)
        _, _, init_xml = self._request("POST", bucket=bucket, key=key, query={"uploads": None})
        root = _ET.fromstring(init_xml)
        ns = {"s3": root.tag.split("}")[0].strip("{")} if "}" in root.tag else {}
        el = root.find("s3:UploadId", ns) if ns else root.find("UploadId")
        upload_id = el.text if el is not None else ""
        if not upload_id:
            raise RuntimeError("Falha ao iniciar multipart upload no Garage.")

        parts_xml = ["<CompleteMultipartUpload>"]
        part_bytes = part_mb * 1024 * 1024
        try:
            with src.open("rb") as fh:
                part_num = 1
                while True:
                    buf = fh.read(part_bytes)
                    if not buf:
                        break
                    _, hdrs, _ = self._request(
                        "PUT",
                        bucket=bucket,
                        key=key,
                        query={"partNumber": part_num, "uploadId": upload_id},
                        body=buf,
                        timeout=300.0,
                    )
                    etag = hdrs.get("ETag") or hdrs.get("etag") or ""
                    parts_xml.append(
                        f"<Part><PartNumber>{part_num}</PartNumber><ETag>{etag}</ETag></Part>"
                    )
                    part_num += 1
            parts_xml.append("</CompleteMultipartUpload>")
            self._request(
                "POST",
                bucket=bucket,
                key=key,
                query={"uploadId": upload_id},
                body="".join(parts_xml).encode("utf-8"),
            )
        except Exception:
            try:
                self._request("DELETE", bucket=bucket, key=key, query={"uploadId": upload_id})
            except Exception:
                pass
            raise
        return key


_MAPPED_RE = re.compile(
    r"^(?:[A-Za-z]:/dados/(?:dados brutos/(?:aurora|gdrive)|aurora|mulungu)|"
    r"/srv/(?:dados_brutos/(?:aurora|gdrive)|dados/(?:aurora|mulungu)))/",
    re.IGNORECASE,
)

_PREFIX_RULES = [
    (re.compile(r"^[A-Za-z]:/dados/dados brutos/aurora/", re.I), "raw/aurora/"),
    (re.compile(r"^[A-Za-z]:/dados/dados brutos/gdrive/", re.I), "raw/gdrive/"),
    (re.compile(r"^[A-Za-z]:/dados/aurora/", re.I), "aurora/"),
    (re.compile(r"^[A-Za-z]:/dados/mulungu/", re.I), "mulungu/"),
    (re.compile(r"^/srv/dados_brutos/aurora/", re.I), "raw/aurora/"),
    (re.compile(r"^/srv/dados_brutos/gdrive/", re.I), "raw/gdrive/"),
    (re.compile(r"^/srv/dados/aurora/", re.I), "aurora/"),
    (re.compile(r"^/srv/dados/mulungu/", re.I), "mulungu/"),
]


def _norm_path(p: str | pathlib.Path) -> str:
    return re.sub(r"/+", "/", str(p).replace("\\", "/"))


def s3_is_mapped_path(local_path: str | pathlib.Path) -> bool:
    return bool(_MAPPED_RE.match(_norm_path(local_path)))


def local_to_s3_key(local_path: str | pathlib.Path) -> str:
    norm = _norm_path(local_path)
    for rx, repl in _PREFIX_RULES:
        if rx.match(norm):
            return rx.sub(repl, norm, count=1).lstrip("/")
    raise ValueError(f"Caminho local fora dos prefixos mapeados para o Garage: {local_path}")


def s3_apply_shadow_prefix(key: str, shadow_prefix: Optional[str] = None) -> str:
    sp = shadow_prefix if shadow_prefix is not None else os.environ.get("GARAGE_SHADOW_PREFIX", "")
    sp = sp.replace("\\", "/").strip().strip("/")
    if not sp:
        return key
    return f"{sp}/{key.lstrip('/')}"


def s3_ensure_local(
    local_path: str | pathlib.Path,
    key: Optional[str] = None,
    bucket: str = "dados",
    client: Optional[GarageS3Client] = None,
    tolerance_sec: float = 2.0,
) -> pathlib.Path:
    dest = pathlib.Path(local_path)
    s3_key = key or local_to_s3_key(dest)
    exists_local = dest.is_file()

    try:
        cli = client or GarageS3Client()
        head_info = cli.head_object(s3_key, bucket=bucket)
    except Exception as exc:
        if exists_local:
            warnings.warn(
                f"Garage inacessível para '{s3_key}' ({exc}). Usando cópia local sem validar atualização."
            )
            return dest
        raise RuntimeError(f"Arquivo ausente localmente e Garage inacessível para '{s3_key}': {exc}") from exc

    if not head_info["exists"]:
        if exists_local:
            warnings.warn(f"Objeto '{s3_key}' não encontrado no Garage; usando arquivo local existente.")
            return dest
        raise FileNotFoundError(f"Arquivo não encontrado localmente nem no Garage: {dest} (key={s3_key})")

    remote_ts = head_info["last_modified_ts"]
    need_download = not exists_local
    if exists_local and remote_ts is not None:
        local_ts = dest.stat().st_mtime
        if (remote_ts - local_ts) > tolerance_sec:
            need_download = True

    if need_download:
        cli.get_file(s3_key, dest, bucket=bucket)
        if remote_ts is not None:
            os.utime(dest, (remote_ts, remote_ts))

    return dest


def s3_ensure_path(local_path: str | pathlib.Path, allow_offline: bool = True) -> pathlib.Path:
    dest = pathlib.Path(local_path)
    if not s3_is_mapped_path(dest):
        return dest
    with with_garage_tunnel(allow_offline=allow_offline) as connected:
        if connected:
            s3_ensure_local(dest)
        elif not dest.is_file():
            raise FileNotFoundError(f"Arquivo ausente localmente e Garage inacessível: {dest}")
    return dest


def s3_sync_up(
    local_path: str | pathlib.Path,
    key: Optional[str] = None,
    bucket: str = "dados",
    client: Optional[GarageS3Client] = None,
    part_mb: int = 32,
    tolerance_sec: float = 2.0,
    shadow_prefix: Optional[str] = None,
    allow_offline: bool = True,
) -> Optional[str]:
    src = pathlib.Path(local_path)
    if not src.is_file():
        raise FileNotFoundError(f"Arquivo local não encontrado: {src}")
    target_key = s3_apply_shadow_prefix(key or local_to_s3_key(src), shadow_prefix=shadow_prefix)

    try:
        cli = client or GarageS3Client()
        head_info = cli.head_object(target_key, bucket=bucket)
        st = src.stat()
        need_upload = (
            not head_info["exists"]
            or head_info["size"] is None
            or st.st_size != head_info["size"]
            or head_info["last_modified_ts"] is None
            or (st.st_mtime - head_info["last_modified_ts"]) > tolerance_sec
        )
        if need_upload:
            cli.put_file(src, target_key, bucket=bucket, part_mb=part_mb)
            post_head = cli.head_object(target_key, bucket=bucket)
            if post_head["exists"] and post_head["last_modified_ts"] is not None:
                os.utime(src, (post_head["last_modified_ts"], post_head["last_modified_ts"]))
        return target_key
    except Exception as exc:
        if allow_offline:
            warnings.warn(
                f"Garage inacessível para upload de '{target_key}' ({exc}). Arquivo salvo apenas localmente."
            )
            return None
        raise


def s3_sync_recent(
    dirs: Optional[Iterable[str | pathlib.Path]] = None,
    since_ts: float = 0.0,
    allow_offline: bool = True,
) -> list[str]:
    if dirs is None:
        if os.name == "nt":
            dirs = [
                os.environ.get("AURORA_DATA_DIR", "C:/dados/aurora"),
                os.environ.get("AURORA_RAW_DIR", "C:/dados/dados brutos/aurora"),
                os.environ.get("MULUNGU_DATA_DIR", "C:/dados/mulungu"),
            ]
        else:
            dirs = [
                os.environ.get("AURORA_DATA_DIR", "/srv/dados/aurora"),
                os.environ.get("AURORA_RAW_DIR", "/srv/dados_brutos/aurora"),
                os.environ.get("MULUNGU_DATA_DIR", "/srv/dados/mulungu"),
            ]

    changed: list[pathlib.Path] = []
    for d in dirs:
        if not d:
            continue
        dp = pathlib.Path(d)
        if not dp.is_dir():
            continue
        for f in dp.rglob("*"):
            if not f.is_file():
                continue
            name = f.name.lower()
            if name.endswith(("-wal", "-shm", ".tmp")) or name.startswith("~$"):
                continue
            try:
                if f.stat().st_mtime >= (since_ts - 1.0) and s3_is_mapped_path(f):
                    changed.append(f)
            except OSError:
                pass

    if not changed:
        return []

    synced: list[str] = []
    with with_garage_tunnel(allow_offline=allow_offline) as connected:
        if not connected:
            warnings.warn(
                f"Garage inacessível no encerramento; {len(changed)} arquivo(s) mantido(s) apenas localmente."
            )
            return []
        cli = GarageS3Client()
        for f in changed:
            res = s3_sync_up(f, client=cli, allow_offline=allow_offline)
            if res:
                synced.append(res)
    return synced


_AUTO_SYNC_REGISTERED = False


def enable_auto_sync(dirs: Optional[Iterable[str | pathlib.Path]] = None) -> None:
    global _AUTO_SYNC_REGISTERED
    if _AUTO_SYNC_REGISTERED:
        return
    _AUTO_SYNC_REGISTERED = True
    t0 = time.time()
    atexit.register(lambda: s3_sync_recent(dirs=dirs, since_ts=t0, allow_offline=True))
