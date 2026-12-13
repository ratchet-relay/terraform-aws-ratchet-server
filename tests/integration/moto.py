#!/usr/bin/env python3
"""Talk to moto with the standard library only. moto does not check signatures.

  moto.py reset                       wipe every resource in moto
  moto.py put NAME FILE               make a secret from FILE, print its ARN
  moto.py dump PREFIX DIR             write each secret under PREFIX to DIR/<name with / as _>
  moto.py names PREFIX                print the names of the secrets under PREFIX
  moto.py policy NAME                 print the resource policy of a secret, or nothing
  moto.py streams GROUP               print the names of the log streams of a log group
  moto.py alarms PREFIX               print the metric alarms whose name starts with PREFIX, as
                                      JSON: name => { namespace, metric, dimensions, actions }
  moto.py volume ID                   print a volume as JSON: { snapshot_id, tags }
  moto.py snapshot VOLUME             snapshot a volume, print the snapshot's id
  moto.py snapshots VOLUME            print the ids of a volume's snapshots

The endpoint is MOTO_ENDPOINT, default http://127.0.0.1:5055.
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

ENDPOINT = os.environ.get("MOTO_ENDPOINT", "http://127.0.0.1:5055").rstrip("/")
# moto takes the service and the region from the credential scope of this header.
def auth(service):
    return f"AWS4-HMAC-SHA256 Credential=test/20260101/us-east-1/{service}/aws4_request, SignedHeaders=host, Signature=0"


def call(op, body, service="secretsmanager", target="secretsmanager"):
    req = urllib.request.Request(
        ENDPOINT + "/",
        data=json.dumps(body).encode(),
        headers={
            "Content-Type": "application/x-amz-json-1.1",
            "X-Amz-Target": f"{target}.{op}",
            "Authorization": auth(service),
        },
    )
    with urllib.request.urlopen(req) as resp:
        return json.load(resp)


def streams(group):
    out, token = [], None
    while True:
        body = {"logGroupName": group, **({"nextToken": token} if token else {})}
        page = call("DescribeLogStreams", body, service="logs", target="Logs_20140328")
        out += [s["logStreamName"] for s in page.get("logStreams", [])]
        token = page.get("nextToken")
        if not token:
            return sorted(out)


# A query protocol call (CloudWatch, EC2): a form in, XML out.
def query(service, version, form):
    req = urllib.request.Request(
        ENDPOINT + "/",
        data=urllib.parse.urlencode({**form, "Version": version}).encode(),
        headers={"Content-Type": "application/x-www-form-urlencoded", "Authorization": auth(service)},
    )
    with urllib.request.urlopen(req) as resp:
        return ET.fromstring(resp.read())


# Elements in whatever namespace the response uses.
def find(e, path):
    return e.find("/".join("{*}" + p for p in path.split("/")))


def findall(e, path):
    return e.findall("/".join("{*}" + p for p in path.split("/")))


def volume(vid):
    v = find(query("ec2", "2016-11-15", {"Action": "DescribeVolumes", "VolumeId.1": vid}), "volumeSet/item")
    snap = find(v, "snapshotId")
    return {
        "snapshot_id": snap.text if snap is not None and snap.text else None,
        "tags": {find(t, "key").text: find(t, "value").text for t in findall(v, "tagSet/item")},
    }


def snapshot(vid):
    return find(query("ec2", "2016-11-15", {"Action": "CreateSnapshot", "VolumeId": vid}), "snapshotId").text


def snapshots(vid):
    root = query("ec2", "2016-11-15", {"Action": "DescribeSnapshots", "Filter.1.Name": "volume-id", "Filter.1.Value.1": vid})
    return sorted(find(s, "snapshotId").text for s in findall(root, "snapshotSet/item"))


# CloudWatch, through its query protocol: XML, in a namespace that the tags carry.
def alarms(prefix):
    out, token = {}, None
    while True:
        form = {"Action": "DescribeAlarms", "AlarmNamePrefix": prefix}
        if token:
            form["NextToken"] = token
        root = query("monitoring", "2010-08-01", form)
        for a in findall(root, "DescribeAlarmsResult/MetricAlarms/member"):
            out[find(a, "AlarmName").text] = {
                "namespace": find(a, "Namespace").text,
                "metric": find(a, "MetricName").text,
                "dimensions": {find(d, "Name").text: find(d, "Value").text for d in findall(a, "Dimensions/member")},
                "actions": sorted(m.text for m in findall(a, "AlarmActions/member")),
            }
        t = find(root, "DescribeAlarmsResult/NextToken")
        token = t.text if t is not None else None
        if not token:
            return out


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
    elif cmd == "streams" and len(argv) == 3:
        print("\n".join(streams(argv[2])))
    elif cmd == "alarms" and len(argv) == 3:
        print(json.dumps(alarms(argv[2]), sort_keys=True))
    elif cmd == "volume" and len(argv) == 3:
        print(json.dumps(volume(argv[2]), sort_keys=True))
    elif cmd == "snapshot" and len(argv) == 3:
        print(snapshot(argv[2]))
    elif cmd == "snapshots" and len(argv) == 3:
        print("\n".join(snapshots(argv[2])))
    elif cmd == "names" and len(argv) == 3:
        print("\n".join(names(argv[2])))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
