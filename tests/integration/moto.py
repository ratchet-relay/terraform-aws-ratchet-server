#!/usr/bin/env python3
"""Talk to moto's Secrets Manager with the standard library only. moto does not check signatures.

  moto.py reset                       wipe every resource in moto
  moto.py put NAME FILE               make a secret from FILE, print its ARN
  moto.py dump PREFIX DIR             write each secret under PREFIX to DIR/<name with / as _>
  moto.py names PREFIX                print the names of the secrets under PREFIX
  moto.py policy NAME                 print the resource policy of a secret, or nothing

The endpoint is MOTO_ENDPOINT, default http://127.0.0.1:5055.
"""
import json
import os
import sys
import urllib.error
import urllib.request

ENDPOINT = os.environ.get("MOTO_ENDPOINT", "http://127.0.0.1:5055").rstrip("/")
# moto takes the region from the credential scope of this header.
AUTH = "AWS4-HMAC-SHA256 Credential=test/20260101/us-east-1/secretsmanager/aws4_request, SignedHeaders=host, Signature=0"


def call(op, body):
    req = urllib.request.Request(
        ENDPOINT + "/",
        data=json.dumps(body).encode(),
        headers={
            "Content-Type": "application/x-amz-json-1.1",
            "X-Amz-Target": "secretsmanager." + op,
            "Authorization": AUTH,
        },
    )
    with urllib.request.urlopen(req) as resp:
        return json.load(resp)


def names(prefix):
    out, token = [], None
    while True:
        body = {"MaxResults": 100, **({"NextToken": token} if token else {})}
        page = call("ListSecrets", body)
        out += [s["Name"] for s in page["SecretList"] if s["Name"].startswith(prefix)]
        token = page.get("NextToken")
        if not token:
            return sorted(out)


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "reset" and len(argv) == 2:
        urllib.request.urlopen(urllib.request.Request(ENDPOINT + "/moto-api/reset", method="POST"))
    elif cmd == "put" and len(argv) == 4:
        with open(argv[3]) as f:
            print(call("CreateSecret", {"Name": argv[2], "SecretString": f.read()})["ARN"])
    elif cmd == "dump" and len(argv) == 4:
        for name in names(argv[2]):
            try:
                value = call("GetSecretValue", {"SecretId": name})["SecretString"]
            except urllib.error.HTTPError as e:
                # A secret with no current value, such as a certificate still to sign: no file.
                if e.code == 400 and b"ResourceNotFoundException" in e.read():
                    continue
                raise
            with open(os.path.join(argv[3], name.replace("/", "_")), "w") as f:
                f.write(value)
    elif cmd == "policy" and len(argv) == 3:
        print(call("GetResourcePolicy", {"SecretId": argv[2]}).get("ResourcePolicy", ""))
    elif cmd == "names" and len(argv) == 3:
        print("\n".join(names(argv[2])))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
