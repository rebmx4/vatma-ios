import base64
import hashlib
import json
import os
import sys
from pathlib import Path
from urllib.parse import parse_qsl, urlsplit

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import store


def page(path, **params):
    while True:
        response = store.read(path, **params)
        yield from response["data"]
        next_url = response.get("links", {}).get("next")
        if not next_url:
            return
        next_page = urlsplit(next_url)
        if next_page.scheme != "https" or next_page.netloc != "api.appstoreconnect.apple.com":
            raise RuntimeError("Unexpected App Store Connect pagination")
        path = next_page.path
        params = dict(parse_qsl(next_page.query))


def digest_value(attribute, salt):
    return hashlib.sha256(salt + attribute.strip().casefold().encode()).hexdigest()


def main():
    salt = os.urandom(16)
    group = store.internal_group()
    testers = {}
    for entry in page(f'/v1/betaGroups/{group["id"]}/betaTesters',
                      **{"fields[betaTesters]": "email,state,inviteType", "limit": 200}):
        attrs = entry["attributes"]
        if attrs.get("email"):
            testers[digest_value(attrs["email"], salt)] = [attrs.get("state"), attrs.get("inviteType")]

    users = {}
    team_readable = True
    try:
        for entry in page("/v1/users", **{"fields[users]": "username,roles,allAppsVisible", "limit": 200}):
            attrs = entry["attributes"]
            if attrs.get("username"):
                users[digest_value(attrs["username"], salt)] = [attrs.get("roles"), attrs.get("allAppsVisible")]
    except RuntimeError as exc:
        if " HTTP 403 " not in str(exc):
            raise
        team_readable = False

    build_id = store.wait_for_build("1.0.0", "3")
    state = store.read(f"/v1/builds/{build_id}/buildBetaDetail", **{
        "fields[buildBetaDetails]": "internalBuildState,externalBuildState",
    })["data"]["attributes"]
    status = {
        "salt": salt.hex(),
        "testers": testers,
        "users": users,
        "team_readable": team_readable,
        "build": state,
    }
    pub_key = serialization.load_pem_public_key(
        Path(".github/gaga-access-check-public.pem").read_bytes()
    )
    aes_key = AESGCM.generate_key(bit_length=256)
    wrapped = pub_key.encrypt(aes_key, padding.OAEP(
        mgf=padding.MGF1(hashes.SHA256()), algorithm=hashes.SHA256(), label=None
    ))
    nonce = os.urandom(12)
    encrypted = AESGCM(aes_key).encrypt(nonce, json.dumps(status).encode(), None)
    data = base64.b64encode(wrapped + nonce + encrypted).decode()
    print(f"::notice title=Gaga access check ciphertext::{data}", flush=True)


if __name__ == "__main__":
    main()
