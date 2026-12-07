#!/usr/bin/env python3
"""Small helper used by the Ergo installers. Standard library only.

  configure-model   Sign in to local Open WebUI as the admin and make sure the model entry exists with
                    the File Context capability on (the PDF fix for Open WebUI 0.13.x).
  test-chat         Send ONE tiny message through the local LiteLLM proxy and print the reply.
                    This is the only call that reaches AWS, and it costs a fraction of a cent.

Secrets are read from environment variables, never from the command line.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request


def call(method, url, payload=None, headers=None, timeout=120):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read().decode()
            return r.status, json.loads(body) if body else {}
    except urllib.error.HTTPError as e:
        return e.code, {"error": e.read().decode()[:300]}
    except (urllib.error.URLError, OSError) as e:
        return 0, {"error": "cannot connect: %s" % e}


def configure_model():
    base = os.environ.get("OWUI_URL", "http://127.0.0.1:8080")
    model_id = os.environ.get("ERGO_UI_MODEL_ID", "ergo")
    name = os.environ.get("ERGO_UI_MODEL_NAME", "Ergo")
    email = os.environ["WEBUI_ADMIN_EMAIL"]
    password = os.environ["WEBUI_ADMIN_PASSWORD"]
    # On the very first start, the web page answers a little before the admin account exists. Retry for up to three minutes.
    for _ in range(90):
        status, body = call("POST", base + "/api/v1/auths/signin", {"email": email, "password": password})
        if status == 200 and "token" in body:
            break
        time.sleep(2)
    if status != 200 or "token" not in body:
        print("configure-model: could not sign in as admin (HTTP %s). Set File Context by hand, see README." % status)
        return 1
    auth = {"Authorization": "Bearer " + body["token"]}
    status, existing = call("GET", base + "/api/v1/models/model?id=" + model_id, headers=auth)
    meta = {
        "description": "Amazon Ergo 1.0 on AWS Bedrock",
        "capabilities": {"vision": False, "file_context": True},
    }
    if status == 200 and existing and existing.get("id") == model_id:
        old_meta = existing.get("meta") or {}
        old_caps = old_meta.get("capabilities") or {}
        old_caps["file_context"] = True
        old_meta["capabilities"] = old_caps
        payload = {
            "id": model_id,
            "base_model_id": existing.get("base_model_id"),
            "name": existing.get("name") or name,
            "meta": old_meta,
            "params": existing.get("params") or {},
            "is_active": True,
        }
        status, out = call("POST", base + "/api/v1/models/model/update", payload, headers=auth)
    else:
        payload = {"id": model_id, "base_model_id": None, "name": name, "meta": meta, "params": {}, "is_active": True}
        status, out = call("POST", base + "/api/v1/models/create", payload, headers=auth)
    if status != 200:
        print("configure-model: Open WebUI answered HTTP %s. Set File Context by hand, see README." % status)
        return 1
    print("configure-model: model '%s' ready with File Context on." % name)
    return 0


def test_chat():
    base = os.environ.get("LITELLM_URL", "http://127.0.0.1:4000")
    key = os.environ["LITELLM_MASTER_KEY"]
    payload = {
        "model": "ergo",
        "messages": [{"role": "user", "content": "Reply with one short sentence saying you are ready."}],
        # Ergo always reasons first, so a tiny limit returns an empty reply. Use 1000 or more.
        "max_tokens": 2000,
    }
    started = time.time()
    status, body = call("POST", base + "/v1/chat/completions", payload, headers={"Authorization": "Bearer " + key}, timeout=180)
    if status != 200:
        print("test-chat: FAILED with HTTP %s: %s" % (status, str(body)[:300]))
        return 1
    text = ((body.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
    if not text.strip():
        print("test-chat: empty reply. Raise max_tokens (Ergo spends some on thinking) and try again.")
        return 1
    print("test-chat: OK in %.1fs. Ergo said: %s" % (time.time() - started, text.strip()[:300]))
    return 0


if __name__ == "__main__":
    cmds = {"configure-model": configure_model, "test-chat": test_chat}
    if len(sys.argv) != 2 or sys.argv[1] not in cmds:
        print("usage: ergo-helper.py [%s]" % "|".join(cmds))
        sys.exit(2)
    sys.exit(cmds[sys.argv[1]]())
