import json
import os
import secrets
import sqlite3
import time
import uuid
from contextlib import contextmanager
from typing import Any

import httpx
from cryptography.fernet import Fernet
from fastapi import FastAPI, Header, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field

APP_VERSION = "1.0.0"
DB_PATH = os.getenv("SPACESHIP_DB", "/data/spaceship.sqlite3")
MASTER_KEY = os.getenv("SPACESHIP_MASTER_KEY", "")
ADMIN_TOKEN = os.getenv("SPACESHIP_ADMIN_TOKEN", "")
MEMBER_TOKENS = {t.strip() for t in os.getenv("SPACESHIP_MEMBER_TOKENS", "").split(",") if t.strip()}
if not MASTER_KEY:
    raise RuntimeError("SPACESHIP_MASTER_KEY is required; generate one with: python -c 'from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())'")
if not ADMIN_TOKEN:
    raise RuntimeError("SPACESHIP_ADMIN_TOKEN is required")
try:
    CIPHER = Fernet(MASTER_KEY.encode())
except Exception as exc:
    raise RuntimeError("SPACESHIP_MASTER_KEY must be a valid Fernet key") from exc

app = FastAPI(title="SpaceShip Organization Model Gateway", version=APP_VERSION)
origins = [x.strip() for x in os.getenv("SPACESHIP_CORS_ORIGINS", "*").split(",") if x.strip()]
app.add_middleware(CORSMiddleware, allow_origins=origins, allow_credentials=False, allow_methods=["GET", "POST", "DELETE"], allow_headers=["Authorization", "Content-Type"])

@contextmanager
def db():
    os.makedirs(os.path.dirname(DB_PATH) or ".", exist_ok=True)
    conn = sqlite3.connect(DB_PATH, timeout=15)
    conn.row_factory = sqlite3.Row
    try:
        conn.executescript("""
        CREATE TABLE IF NOT EXISTS providers(id TEXT PRIMARY KEY, name TEXT NOT NULL, type TEXT NOT NULL, base_url TEXT NOT NULL, model TEXT NOT NULL, badge TEXT, encrypted_key BLOB NOT NULL, enabled INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS usage(id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, provider_id TEXT NOT NULL, model TEXT NOT NULL, actor TEXT NOT NULL, status INTEGER NOT NULL, input_chars INTEGER NOT NULL, output_chars INTEGER NOT NULL);
        """)
        yield conn
        conn.commit()
    finally:
        conn.close()

def actor(authorization: str | None, admin: bool = False) -> str:
    token = authorization.removeprefix("Bearer ").strip() if authorization else ""
    if not token:
        raise HTTPException(401, "需要 SpaceShip 访问令牌")
    if secrets.compare_digest(token, ADMIN_TOKEN):
        return "admin"
    if not admin and any(secrets.compare_digest(token, known) for known in MEMBER_TOKENS):
        return "member"
    raise HTTPException(403 if token else 401, "令牌无效或权限不足")

def public_provider(row: sqlite3.Row) -> dict[str, Any]:
    return {"id": row["id"], "name": row["name"], "type": row["type"], "baseURL": row["base_url"], "model": row["model"], "badge": row["badge"] or "API", "hasApiKey": bool(row["encrypted_key"]), "enabled": bool(row["enabled"])}

def get_provider(conn, pid: str):
    row = conn.execute("SELECT * FROM providers WHERE id=? AND enabled=1", (pid,)).fetchone()
    if not row:
        raise HTTPException(404, "模型服务不存在或已停用")
    return row

def model_request(provider: sqlite3.Row, api_key: str, messages: list[dict[str, str]]) -> tuple[str, int, int]:
    typ, base, model = provider["type"], provider["base_url"].rstrip("/"), provider["model"]
    safe_messages = [{"role": m.get("role", "user"), "content": m.get("content", "")} for m in messages if m.get("role") in ("user", "assistant", "system")]
    with httpx.Client(timeout=90, follow_redirects=False) as client:
        if typ == "anthropic":
            url = base + ("/messages" if base.endswith("/v1") else "/v1/messages")
            response = client.post(url, headers={"x-api-key": api_key, "anthropic-version": "2023-06-01"}, json={"model": model, "max_tokens": 2048, "messages": [m for m in safe_messages if m["role"] != "system"], **({"system": "\n".join(m["content"] for m in safe_messages if m["role"] == "system")} if any(m["role"] == "system" for m in safe_messages) else {})})
            response.raise_for_status(); data = response.json(); content = "\n".join(x.get("text", "") for x in data.get("content", []) if x.get("type") == "text")
            inp, out = data.get("usage", {}).get("input_tokens", 0), data.get("usage", {}).get("output_tokens", 0)
        elif typ == "gemini":
            url = f"{base}/v1beta/models/{model}:generateContent"
            contents = [{"role": "model" if m["role"] == "assistant" else "user", "parts": [{"text": m["content"]}]} for m in safe_messages if m["role"] != "system"]
            response = client.post(url, params={"key": api_key}, json={"contents": contents, "generationConfig": {"maxOutputTokens": 2048}})
            response.raise_for_status(); data = response.json(); content = "\n".join(p.get("text", "") for p in data.get("candidates", [{}])[0].get("content", {}).get("parts", []))
            inp, out = data.get("usageMetadata", {}).get("promptTokenCount", 0), data.get("usageMetadata", {}).get("candidatesTokenCount", 0)
        else:
            root = base if base.endswith("/v1") else base + "/v1"
            response = client.post(root + "/chat/completions", headers={"Authorization": f"Bearer {api_key}"}, json={"model": model, "messages": safe_messages, "max_tokens": 2048, "temperature": 0.7})
            response.raise_for_status(); data = response.json(); content = data.get("choices", [{}])[0].get("message", {}).get("content", "")
            if isinstance(content, list): content = "\n".join(x.get("text", "") for x in content if isinstance(x, dict))
            inp, out = data.get("usage", {}).get("prompt_tokens", 0), data.get("usage", {}).get("completion_tokens", 0)
    return str(content), int(inp or 0), int(out or 0)

def model_error(exc: Exception):
    if isinstance(exc, httpx.TimeoutException):
        raise HTTPException(504, "模型服务请求超时")
    if isinstance(exc, httpx.HTTPStatusError):
        detail = exc.response.text[:400]
        raise HTTPException(502, f"模型服务返回 HTTP {exc.response.status_code}: {detail}")
    if isinstance(exc, httpx.HTTPError):
        raise HTTPException(502, f"无法连接模型服务: {str(exc)[:300]}")
    raise HTTPException(502, f"模型响应处理失败: {str(exc)[:300]}")

class ProviderInput(BaseModel):
    id: str | None = None
    name: str = Field(min_length=1, max_length=80)
    type: str
    baseURL: str = Field(min_length=8, max_length=500)
    model: str = Field(min_length=1, max_length=200)
    badge: str | None = None
    apiKey: str | None = None
    makeDefault: bool = False

class DefaultInput(BaseModel):
    providerId: str

class ChatInput(BaseModel):
    providerId: str | None = None
    messages: list[dict[str, str]] = Field(min_length=1, max_length=80)

@app.get("/health")
def health():
    return {"ok": True, "service": "spaceship-model-gateway", "version": APP_VERSION}

@app.get("/api/models")
def models(authorization: str | None = Header(default=None)):
    actor(authorization)
    with db() as conn:
        providers = [public_provider(r) for r in conn.execute("SELECT * FROM providers WHERE enabled=1 ORDER BY created_at")]
        default = conn.execute("SELECT value FROM settings WHERE key='default_provider'").fetchone()
    return {"providers": providers, "defaultProvider": default["value"] if default else ""}

@app.post("/api/admin/providers")
def save_provider(data: ProviderInput, authorization: str | None = Header(default=None)):
    actor(authorization, admin=True)
    if data.type not in ("openai", "openai-compatible", "anthropic", "gemini"):
        raise HTTPException(400, "不支持的模型接口类型")
    if not data.baseURL.startswith(("https://", "http://")):
        raise HTTPException(400, "API 地址必须为 HTTP 或 HTTPS")
    pid = data.id or str(uuid.uuid4())
    now = int(time.time())
    with db() as conn:
        old = conn.execute("SELECT * FROM providers WHERE id=?", (pid,)).fetchone()
        if data.apiKey:
            encrypted = CIPHER.encrypt(data.apiKey.encode())
        elif old:
            encrypted = old["encrypted_key"]
        else:
            raise HTTPException(400, "新增模型必须填写 API 密钥")
        conn.execute("INSERT INTO providers(id,name,type,base_url,model,badge,encrypted_key,enabled,created_at,updated_at) VALUES(?,?,?,?,?,?,?,1,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,type=excluded.type,base_url=excluded.base_url,model=excluded.model,badge=excluded.badge,encrypted_key=excluded.encrypted_key,enabled=1,updated_at=excluded.updated_at", (pid,data.name,data.type,data.baseURL,data.model,data.badge or "API",encrypted,now,now))
        if data.makeDefault or not conn.execute("SELECT 1 FROM settings WHERE key='default_provider'").fetchone():
            conn.execute("INSERT INTO settings(key,value) VALUES('default_provider',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", (pid,))
        return {"provider": public_provider(get_provider(conn,pid))}

@app.delete("/api/admin/providers/{pid}")
def delete_provider(pid: str, authorization: str | None = Header(default=None)):
    actor(authorization, admin=True)
    with db() as conn:
        conn.execute("DELETE FROM providers WHERE id=?", (pid,))
        conn.execute("DELETE FROM settings WHERE key='default_provider' AND value=?", (pid,))
    return {"ok": True}

@app.post("/api/admin/models/default")
def set_default(data: DefaultInput, authorization: str | None = Header(default=None)):
    actor(authorization, admin=True)
    with db() as conn:
        get_provider(conn, data.providerId)
        conn.execute("INSERT INTO settings(key,value) VALUES('default_provider',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", (data.providerId,))
    return {"ok": True}

@app.post("/api/admin/providers/{pid}/test")
def test_provider(pid: str, authorization: str | None = Header(default=None)):
    actor(authorization, admin=True)
    with db() as conn:
        p = get_provider(conn, pid)
        key = CIPHER.decrypt(p["encrypted_key"]).decode()
    try:
        text, _, _ = model_request(p, key, [{"role":"user", "content":"Reply with exactly: SpaceShip connection OK"}])
        return {"content": text[:500]}
    except Exception as exc:
        model_error(exc)

@app.post("/api/chat/completions")
def chat(data: ChatInput, authorization: str | None = Header(default=None)):
    who = actor(authorization)
    with db() as conn:
        if data.providerId:
            p = get_provider(conn, data.providerId)
        else:
            selected = conn.execute("SELECT value FROM settings WHERE key='default_provider'").fetchone()
            if not selected: raise HTTPException(503, "组织管理员尚未设置默认模型")
            p = get_provider(conn, selected["value"])
        key = CIPHER.decrypt(p["encrypted_key"]).decode()
    try:
        content, inp, out = model_request(p, key, data.messages)
        status = 200
    except Exception as exc:
        status = 502
        try:
            with db() as conn: conn.execute("INSERT INTO usage(at,provider_id,model,actor,status,input_chars,output_chars) VALUES(?,?,?,?,?,?,?)", (int(time.time()),p["id"],p["model"],who,status,sum(len(m.get("content", "")) for m in data.messages),0))
        except Exception: pass
        model_error(exc)
    with db() as conn:
        conn.execute("INSERT INTO usage(at,provider_id,model,actor,status,input_chars,output_chars) VALUES(?,?,?,?,?,?,?)", (int(time.time()),p["id"],p["model"],who,status,inp or sum(len(m.get("content", "")) for m in data.messages),out or len(content)))
    return {"content": content, "providerId": p["id"], "model": p["model"]}

@app.get("/api/admin/usage")
def usage(authorization: str | None = Header(default=None)):
    actor(authorization, admin=True)
    with db() as conn:
        rows = conn.execute("SELECT provider_id,model,COUNT(*) requests,SUM(input_chars) input_chars,SUM(output_chars) output_chars,MAX(at) last_at FROM usage GROUP BY provider_id,model ORDER BY last_at DESC").fetchall()
    return {"usage": [dict(r) for r in rows]}
