from __future__ import annotations

import hashlib
import hmac
import re
import secrets


PBKDF2_ITERATIONS = 120_000
USERNAME_RE = re.compile(r"^[a-zA-Z0-9_]{3,24}$")


def normalize_username(raw: str) -> str:
    return raw.strip().lower()


def validate_username(raw: str) -> str:
    username = normalize_username(raw)
    if not USERNAME_RE.match(username):
        raise ValueError("用户名需为 3~24 位字母、数字或下划线")
    return username


def validate_password(raw: str) -> str:
    if len(raw) < 4 or len(raw) > 64:
        raise ValueError("密码长度需在 4~64 位之间")
    return raw


def validate_nickname(raw: str) -> str:
    nick = raw.strip()
    if not nick or len(nick) > 24:
        raise ValueError("昵称长度需在 1~24 个字符之间")
    return nick


def hash_password(password: str) -> str:
    salt = secrets.token_hex(16)
    digest = hashlib.pbkdf2_hmac(
        "sha256",
        password.encode("utf-8"),
        salt.encode("ascii"),
        PBKDF2_ITERATIONS,
    ).hex()
    return f"pbkdf2_sha256${PBKDF2_ITERATIONS}${salt}${digest}"


def verify_password(password: str, stored_hash: str) -> bool:
    try:
        scheme, iter_str, salt, expected = stored_hash.split("$", 3)
        if scheme != "pbkdf2_sha256":
            return False
        iterations = int(iter_str)
    except ValueError:
        return False

    actual = hashlib.pbkdf2_hmac(
        "sha256",
        password.encode("utf-8"),
        salt.encode("ascii"),
        iterations,
    ).hex()
    return hmac.compare_digest(actual, expected)


def generate_token() -> str:
    return secrets.token_urlsafe(32)
