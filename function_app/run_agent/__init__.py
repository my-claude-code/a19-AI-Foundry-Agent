import azure.functions as func
import json
import os
import logging
import urllib.request
import urllib.error
import time

OPENAI_ENDPOINT  = os.environ["OPENAI_ENDPOINT"].rstrip("/") + "/"
OPENAI_DEPLOY    = os.environ["OPENAI_DEPLOYMENT"]
VM_RG            = os.environ["VM_RESOURCE_GROUP"]
VM_NAME          = os.environ["VM_NAME"]
SUBSCRIPTION_ID  = os.environ["SUBSCRIPTION_ID"]
AGENT_ID         = os.environ.get("AGENT_ID", "")
OAI_API_VERSION  = "2024-05-01-preview"


def get_token(resource):
    endpoint = os.environ["IDENTITY_ENDPOINT"]
    header   = os.environ["IDENTITY_HEADER"]
    url = f"{endpoint}?api-version=2019-08-01&resource={resource}"
    req = urllib.request.Request(url, headers={"X-IDENTITY-HEADER": header})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())["access_token"]


def oai(method, path, token, body=None):
    url  = f"{OPENAI_ENDPOINT}openai{path}?api-version={OAI_API_VERSION}"
    data = json.dumps(body).encode() if body is not None else None
    req  = urllib.request.Request(
        url, data=data, method=method,
        headers={
            "Authorization":  f"Bearer {token}",
            "Content-Type":   "application/json",
            "OpenAI-Beta":    "assistants=v2",
        },
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        body = r.read()
        return json.loads(body) if body else {}


def run_script_on_vm(script_name, mgmt_token):
    url  = (f"https://management.azure.com/subscriptions/{SUBSCRIPTION_ID}"
            f"/resourceGroups/{VM_RG}/providers/Microsoft.Compute"
            f"/virtualMachines/{VM_NAME}/runCommand?api-version=2023-03-01")
    body = {"commandId": "RunShellScript",
            "script": [f"bash /home/ivansto/scripts/{script_name}"]}
    req  = urllib.request.Request(
        url, data=json.dumps(body).encode(), method="POST",
        headers={"Authorization": f"Bearer {mgmt_token}",
                 "Content-Type": "application/json"},
    )
    async_url = None
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            async_url = r.headers.get("Azure-AsyncOperation") or r.headers.get("Location")
            r.read()
    except urllib.error.HTTPError as e:
        if e.code == 202:
            async_url = e.headers.get("Azure-AsyncOperation") or e.headers.get("Location")
        else:
            raise

    deadline = time.time() + 120
    while time.time() < deadline:
        time.sleep(5)
        poll = urllib.request.Request(
            async_url, headers={"Authorization": f"Bearer {mgmt_token}"})
        with urllib.request.urlopen(poll, timeout=30) as r:
            result = json.loads(r.read())
        status = result.get("status", "").lower()
        if status == "succeeded":
            try:
                return result["properties"]["output"]["value"][0]["message"]
            except (KeyError, IndexError):
                return "Script completed successfully."
        elif status in ("failed", "canceled"):
            return f"Script failed: {result.get('error', {}).get('message', 'unknown error')}"
    return "Timed out waiting for script output."


def main(req: func.HttpRequest) -> func.HttpResponse:
    if not AGENT_ID:
        return func.HttpResponse(
            json.dumps({"error": "AGENT_ID not configured — run deploy.sh first."}),
            status_code=500, mimetype="application/json")

    try:
        message = req.get_json().get("message", "")
    except Exception:
        return func.HttpResponse(
            json.dumps({"error": "Body must be JSON with a 'message' field"}),
            status_code=400, mimetype="application/json")

    if not message:
        return func.HttpResponse(
            json.dumps({"error": "'message' is required"}),
            status_code=400, mimetype="application/json")

    try:
        oai_token  = get_token("https://cognitiveservices.azure.com/")
        mgmt_token = get_token("https://management.azure.com/")

        # Create thread + message
        thread    = oai("POST", "/threads", oai_token)
        thread_id = thread["id"]
        oai("POST", f"/threads/{thread_id}/messages", oai_token,
            {"role": "user", "content": message})

        # Start run
        run    = oai("POST", f"/threads/{thread_id}/runs", oai_token,
                     {"assistant_id": AGENT_ID})
        run_id = run["id"]

        # Poll
        final_response = None
        deadline = time.time() + 240

        while time.time() < deadline:
            time.sleep(3)
            run = oai("GET", f"/threads/{thread_id}/runs/{run_id}", oai_token)
            status = run["status"]

            if status == "completed":
                msgs = oai("GET", f"/threads/{thread_id}/messages", oai_token)
                for msg in msgs["data"]:
                    if msg["role"] == "assistant":
                        final_response = msg["content"][0]["text"]["value"]
                        break
                break

            elif status == "requires_action":
                tool_calls = run["required_action"]["submit_tool_outputs"]["tool_calls"]
                outputs = []
                for tc in tool_calls:
                    if tc["function"]["name"] == "run_script":
                        args        = json.loads(tc["function"]["arguments"])
                        script_name = args["script_name"]
                        logging.info("Executing %s on %s", script_name, VM_NAME)
                        result = run_script_on_vm(script_name, mgmt_token)
                        outputs.append({"tool_call_id": tc["id"], "output": result})

                oai("POST",
                    f"/threads/{thread_id}/runs/{run_id}/submit_tool_outputs",
                    oai_token, {"tool_outputs": outputs})

            elif status in ("failed", "expired", "cancelled"):
                return func.HttpResponse(
                    json.dumps({"error": f"Agent run {status}"}),
                    status_code=500, mimetype="application/json")

        # Clean up thread
        try:
            oai("DELETE", f"/threads/{thread_id}", oai_token)
        except Exception:
            pass

        return func.HttpResponse(
            json.dumps({"response": final_response or "No response from agent."}),
            mimetype="application/json")

    except Exception as exc:
        logging.error("Error: %s", exc)
        return func.HttpResponse(
            json.dumps({"error": str(exc)}),
            status_code=500, mimetype="application/json")
