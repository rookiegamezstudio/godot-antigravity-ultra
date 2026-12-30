#!/usr/bin/env python3
"""Strict ACP v1 JSON-RPC 2.0 mock server for testing AgyAcpClient."""

import json
import sys


def send(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def log_err(msg: str) -> None:
    sys.stderr.write(msg + "\n")
    sys.stderr.flush()


def main() -> int:
    authenticated = False
    active_session = ""
    current_model = "gemini-neon"
    current_thought = "high"
    current_mode = "auto"
    pending_perm_id = None
    pending_prompt_req_id = None
    pending_cancel_mode = False

    def config_options_payload() -> list:
        return [
            {
                "id": "model",
                "name": "Model",
                "category": "model",
                "type": "select",
                "currentValue": current_model,
                "options": [
                    {"value": "gemini-neon", "name": "Gemini Neon"},
                    {"value": "gemini-carbon", "name": "Gemini Carbon"},
                    {"value": "gemini-helium", "name": "Gemini Helium"},
                ],
            },
            {
                "id": "thought_level",
                "name": "Thinking Level",
                "category": "thought_level",
                "type": "select",
                "currentValue": current_thought,
                "options": [
                    {"value": "low", "name": "Low"},
                    {"value": "high", "name": "High"},
                    {"value": "extra", "name": "Extra"},
                ],
            },
            {
                "id": "mode",
                "name": "Mode",
                "category": "mode",
                "type": "select",
                "currentValue": current_mode,
                "options": [
                    {"value": "default", "name": "Default"},
                    {"value": "auto", "name": "Auto"},
                    {"value": "plan", "name": "Plan"},
                ],
            },
        ]

    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError as exc:
            log_err(f"Bad JSON: {exc}")
            continue

        # Handle client response to our session/request_permission request
        if "method" not in msg and "id" in msg:
            resp_id = msg["id"]
            if pending_perm_id is not None and resp_id == pending_perm_id:
                outcome = msg.get("result", {}).get("outcome", {})
                pending_perm_id = None
                if pending_cancel_mode or outcome.get("outcome") == "cancelled":
                    pending_cancel_mode = False
                    if pending_prompt_req_id is not None:
                        send({
                            "jsonrpc": "2.0",
                            "id": pending_prompt_req_id,
                            "result": {"stopReason": "cancelled"},
                        })
                        pending_prompt_req_id = None
                else:
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": active_session,
                            "update": {
                                "sessionUpdate": "agent_message_chunk",
                                "content": {
                                    "type": "text",
                                    "text": f"Approved ({outcome.get('optionId', '')}) on {current_model}.",
                                },
                            },
                        },
                    })
                    send({
                        "jsonrpc": "2.0",
                        "id": pending_prompt_req_id,
                        "result": {"stopReason": "end_turn"},
                    })
                    pending_prompt_req_id = None
            continue

        method = msg.get("method", "")
        req_id = msg.get("id")
        params = msg.get("params") or {}

        if method == "initialize":
            assert params.get("protocolVersion") == 1, "Expected protocolVersion 1"
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": 1,
                    "agentCapabilities": {
                        "loadSession": True,
                        "promptCapabilities": {"image": True, "embeddedContext": True},
                        "mcpCapabilities": {"http": True, "sse": False},
                        "auth": {"status": {}, "logout": {}},
                        "sessionCapabilities": {
                            "resume": {},
                            "close": {},
                            "options": {},
                        },
                    },
                    "agentInfo": {
                        "name": "mock-agy-acp",
                        "title": "Mock Antigravity ACP Server",
                        "version": "1.0.0",
                    },
                    "authMethods": [
                        {"id": "oauth-personal", "name": "Continue with Google"},
                        {"id": "terminal-login", "name": "Terminal login", "type": "terminal", "args": ["--login"]},
                        {"id": "gemini-api-key", "name": "Gemini API key"},
                    ],
                },
            })
        elif method == "auth/status":
            if authenticated:
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "state": "authenticated",
                        "accounts": [{"label": "Google AI Ultra", "email": "ultra@example.com", "active": True}],
                    },
                })
            else:
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"state": "unauthenticated", "accounts": []},
                })
        elif method == "authenticate":
            method_id = params.get("methodId", "")
            if method_id == "terminal-login":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32602, "message": "Terminal auth method cannot use authenticate RPC"},
                })
            elif method_id in ("oauth-personal", "gemini-api-key", "agent-platform"):
                authenticated = True
                send({"jsonrpc": "2.0", "id": req_id, "result": {}})
                send({
                    "jsonrpc": "2.0",
                    "method": "auth/status_update",
                    "params": {
                        "state": "authenticated",
                        "accounts": [{"label": "Google AI Ultra", "email": "ultra@example.com", "active": True}],
                    },
                })
            else:
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32602, "message": f"Unknown auth method: {method_id}"},
                })
        elif method == "logout":
            authenticated = False
            active_session = ""
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif method == "session/new":
            if not authenticated:
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32000, "message": "Authentication required"},
                })
                continue
            # Validate McpServerHttp strict ACP v1 schema
            mcp_servers = params.get("mcpServers", [])
            if not isinstance(mcp_servers, list):
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32602, "message": "mcpServers must be an array"},
                })
                continue
            for srv in mcp_servers:
                if srv.get("type") != "http" or not srv.get("name") or not srv.get("url"):
                    send({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32602, "message": "Invalid McpServerHttp entry"},
                    })
                    continue
                if not isinstance(srv.get("headers"), list):
                    send({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32602, "message": "McpServerHttp.headers must be an array"},
                    })
                    continue
                for h in srv["headers"]:
                    if not isinstance(h, dict) or "name" not in h or "value" not in h:
                        send({
                            "jsonrpc": "2.0",
                            "id": req_id,
                            "error": {"code": -32602, "message": "Header entry requires name and value"},
                        })
                        continue
            active_session = "sess_ultra_001"
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "sessionId": active_session,
                    "configOptions": config_options_payload(),
                },
            })
        elif method == "session/set_config_option":
            cid = params.get("configId")
            val = params.get("value")
            if cid == "model":
                current_model = str(val)
            elif cid == "thought_level":
                current_thought = str(val)
            elif cid == "mode":
                current_mode = str(val)
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"configOptions": config_options_payload()},
            })
        elif method == "session/prompt":
            text = ""
            for blk in params.get("prompt", []):
                if blk.get("type") == "text":
                    text += blk.get("text", "")
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": active_session,
                    "update": {
                        "sessionUpdate": "agent_thought_chunk",
                        "content": {"type": "text", "text": "Inspecting Godot 4.8 scene..."},
                    },
                },
            })
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": active_session,
                    "update": {
                        "sessionUpdate": "plan",
                        "entries": [
                            {"content": "Inspect scene tree", "status": "completed"},
                            {"content": "Add Trail3D node", "status": "in_progress"},
                        ],
                    },
                },
            })
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": active_session,
                    "update": {
                        "sessionUpdate": "tool_call",
                        "toolCallId": "call_diff_1",
                        "title": "Edit res://player.gd",
                        "kind": "edit",
                        "status": "completed",
                        "content": [
                            {
                                "type": "diff",
                                "path": "res://player.gd",
                                "oldText": "var speed = 5.0",
                                "newText": "var speed = 8.0",
                            }
                        ],
                    },
                },
            })
            # Ask permission with id=1 (deliberately collides with client request ids to test dispatch!)
            pending_perm_id = 1
            pending_prompt_req_id = req_id
            pending_cancel_mode = "cancel" in text.lower()
            send({
                "jsonrpc": "2.0",
                "id": pending_perm_id,
                "method": "session/request_permission",
                "params": {
                    "sessionId": active_session,
                    "toolCall": {
                        "toolCallId": "call_perm_1",
                        "title": "Run build check",
                        "kind": "execute",
                    },
                    "options": [
                        {"optionId": "allow_once", "name": "Allow", "kind": "allow_once"},
                        {"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
                    ],
                },
            })
        elif method == "session/cancel":
            # Wait for client's cancelled permission response (or finish immediately if none pending).
            if pending_perm_id is None and pending_prompt_req_id is not None:
                send({
                    "jsonrpc": "2.0",
                    "id": pending_prompt_req_id,
                    "result": {"stopReason": "cancelled"},
                })
                pending_prompt_req_id = None
            else:
                pending_cancel_mode = True
        elif method == "session/close":
            active_session = ""
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        else:
            if req_id is not None:
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"Method not found: {method}"},
                })

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
