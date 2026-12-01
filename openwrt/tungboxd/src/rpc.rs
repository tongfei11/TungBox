use crate::config::AppConfig;
use crate::core_mgr::{clash_api_get_json, clash_api_select_node, clash_api_set_mode, inspect_core};
use crate::state::{now_unix, DaemonState, RuntimeApplier};
use crate::subscription::{
    fetch_url_proxy_first, list_subscriptions, preview_import, save_subscription, SubscriptionMeta,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::sync::{Arc, Mutex};

#[derive(Debug, Deserialize)]
pub struct RpcRequest {
    pub method: String,
    #[serde(default)]
    pub params: Value,
    /// Caller permission passed by rpcd/ucode bridge ("read" | "write")
    #[serde(default = "default_read_role")]
    pub role: String,
}

fn default_read_role() -> String {
    "read".to_string()
}

#[derive(Debug, Serialize)]
pub struct RpcResponse {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

impl RpcResponse {
    pub fn ok(data: Value) -> Self {
        Self {
            ok: true,
            data: Some(data),
            error: None,
        }
    }
    pub fn err(msg: impl Into<String>) -> Self {
        Self {
            ok: false,
            data: None,
            error: Some(msg.into()),
        }
    }
}

fn requires_write_role(method: &str) -> bool {
    !matches!(
        method,
        "status"
            | "get_config"
            | "get_task"
            | "list_subscriptions"
            | "preview_subscription"
            | "list_proxies"
            | "list_connections"
            | "list_logs"
            | "core_info"
    )
}

pub fn dispatch_rpc(
    req: RpcRequest,
    state: &mut DaemonState,
    applier: &dyn RuntimeApplier,
) -> RpcResponse {
    if requires_write_role(&req.method) && req.role != "write" {
        return RpcResponse::err(format!(
            "permission denied: method '{}' requires write role",
            req.method
        ));
    }

    match req.method.as_str() {
        "status" => {
            let pending = req_pending_task(state);
            RpcResponse::ok(json!({
                "enabled": state.active_config.enabled,
                "outbound_mode": state.active_config.outbound_mode,
                "dns_mode": state.active_config.dns_mode,
                "active_subscription": state.active_config.active_subscription,
                "lan_proxy_configured": state.active_config.lan_proxy.enabled,
                "lan_proxy_effective": state.active_config.is_lan_proxy_effective(),
                "lan_proxy_addr": format!("{}:{}", state.active_config.lan_proxy.listen_addr, state.active_config.lan_proxy.port),
                "desired_revision": state.desired_config.revision,
                "active_revision": state.active_config.revision,
                "confirmed_revision": state.last_known_good.revision,
                "degraded_reason": state.degraded_reason,
                "pending_task": pending,
                "core": inspect_core(&state.active_config.core.binary_path),
            }))
        }

        "get_config" => RpcResponse::ok(json!({
            "active": state.active_config.redacted(),
            "desired": state.desired_config.redacted(),
            "revision": state.active_config.revision,
        })),

        "get_task" => {
            let Some(task_id) = req.params.get("task_id").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.task_id");
            };
            match state.tasks.get(task_id) {
                Some(t) => RpcResponse::ok(json!(t)),
                None => RpcResponse::err(format!("task '{task_id}' not found")),
            }
        }

        "apply_config" => {
            let expected_revision = req
                .params
                .get("expected_revision")
                .and_then(|v| v.as_u64())
                .unwrap_or(0);
            let idempotency_key = req
                .params
                .get("idempotency_key")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string());
            let Some(cfg_val) = req.params.get("config") else {
                return RpcResponse::err("missing params.config");
            };
            let candidate: AppConfig = match serde_json::from_value(cfg_val.clone()) {
                Ok(c) => c,
                Err(e) => return RpcResponse::err(format!("invalid config payload: {e}")),
            };
            match state.apply_candidate(candidate, expected_revision, idempotency_key, applier) {
                Ok(task) => RpcResponse::ok(json!(task)),
                Err(e) => RpcResponse::err(e),
            }
        }

        "confirm_task" => {
            let Some(task_id) = req.params.get("task_id").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.task_id");
            };
            match state.confirm_task(task_id, applier) {
                Ok(task) => RpcResponse::ok(json!(task)),
                Err(e) => RpcResponse::err(e),
            }
        }

        "set_mode" => {
            let Some(mode_str) = req.params.get("mode").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.mode");
            };
            let parsed = match mode_str {
                "rule" => crate::config::OutboundMode::Rule,
                "global" => crate::config::OutboundMode::Global,
                "direct" => crate::config::OutboundMode::Direct,
                other => return RpcResponse::err(format!("invalid mode '{other}'")),
            };
            if state.active_config.enabled {
                if let Err(e) = clash_api_set_mode(
                    &state.active_config.core.clash_api_addr,
                    &state.active_config.core.clash_api_secret,
                    mode_str,
                ) {
                    return RpcResponse::err(e);
                }
            }
            state.active_config.outbound_mode = parsed;
            state.desired_config.outbound_mode = parsed;
            state.last_known_good.outbound_mode = parsed;
            let _ = state
                .desired_config
                .save_atomic(&state.data_dir.join("config.json"));
            RpcResponse::ok(json!({ "outbound_mode": parsed }))
        }

        "select_node" => {
            let Some(group) = req.params.get("group").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.group");
            };
            let Some(node) = req.params.get("node").and_then(|v| v.as_str()) else {
                return RpcResponse::err("missing params.node");
            };
            if !state.active_config.enabled {
                return RpcResponse::err("transparent proxy is not running");
            }
            match clash_api_select_node(
                &state.active_config.core.clash_api_addr,
                &state.active_config.core.clash_api_secret,
                group,
                node,
            ) {
                Ok(()) => RpcResponse::ok(json!({ "group": group, "node": node })),
                Err(e) => RpcResponse::err(e),
            }
        }

        "list_subscriptions" => {
            let subs: Vec<SubscriptionMeta> = list_subscriptions(&state.data_dir)
                .into_iter()
                .map(|m| m.redacted())
                .collect();
            RpcResponse::ok(json!({
                "active_subscription": state.active_config.active_subscription,
                "items": subs,
            }))
        }

        "preview_subscription" => {
            let content_opt = req
                .params
                .get("content")
                .and_then(|v| v.as_str())
                .map(|s| s.trim())
                .filter(|s| !s.is_empty());
            let url_opt = req
                .params
                .get("url")
                .and_then(|v| v.as_str())
                .map(|s| s.trim())
                .filter(|s| !s.is_empty());

            let raw = if let Some(content) = content_opt {
                content.to_string()
            } else if let Some(url) = url_opt {
                let proxy = if state.active_config.enabled && state.active_config.core.proxy_first_fetch {
                    Some("http://127.0.0.1:17890")
                } else {
                    None
                };
                match fetch_url_proxy_first(url, proxy) {
                    Ok((text, _used_proxy)) => text,
                    Err(e) => return RpcResponse::err(e),
                }
            } else {
                return RpcResponse::err("请填写订阅 URL 或粘贴订阅内容");
            };

            match preview_import(&raw) {
                Ok(preview) => RpcResponse::ok(json!({
                    "format": preview.format,
                    "node_count": preview.node_count,
                    "protocols": preview.protocols,
                    "skipped": preview.skipped,
                })),
                Err(e) => RpcResponse::err(e),
            }
        }

        "import_subscription" => {
            let name = req
                .params
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("Imported Subscription")
                .trim()
                .to_string();
            let source_type = req
                .params
                .get("source_type")
                .and_then(|v| v.as_str())
                .unwrap_or("text")
                .to_string();
            let content_opt = req
                .params
                .get("content")
                .and_then(|v| v.as_str())
                .map(|s| s.trim())
                .filter(|s| !s.is_empty());
            let source_url = req
                .params
                .get("url")
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());

            let raw = if let Some(content) = content_opt {
                content.to_string()
            } else if let Some(ref url) = source_url {
                let proxy = if state.active_config.enabled && state.active_config.core.proxy_first_fetch {
                    Some("http://127.0.0.1:17890")
                } else {
                    None
                };
                match fetch_url_proxy_first(url, proxy) {
                    Ok((text, _)) => text,
                    Err(e) => return RpcResponse::err(e),
                }
            } else {
                return RpcResponse::err("请填写订阅 URL 或粘贴订阅内容");
            };

            let preview = match preview_import(&raw) {
                Ok(p) => p,
                Err(e) => return RpcResponse::err(e),
            };
            let id = format!("sub-{}", now_unix());
            let meta = SubscriptionMeta {
                id: id.clone(),
                name,
                source_type,
                source_url,
                node_count: preview.node_count,
                updated_at: now_unix(),
                last_error: None,
                selected_outbounds: Default::default(),
            };
            if let Err(e) = save_subscription(&state.data_dir, &meta, &preview.outbounds) {
                return RpcResponse::err(e);
            }
            RpcResponse::ok(json!({
                "subscription": meta.redacted(),
                "skipped": preview.skipped,
            }))
        }

        "list_proxies" => {
            if !state.active_config.enabled {
                return RpcResponse::ok(json!({ "proxies": {} }));
            }
            match clash_api_get_json(
                &state.active_config.core.clash_api_addr,
                &state.active_config.core.clash_api_secret,
                "/proxies",
            ) {
                Ok(v) => RpcResponse::ok(v),
                Err(e) => RpcResponse::err(e),
            }
        }

        "list_connections" => {
            let offset = req.params.get("offset").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
            let limit = req.params.get("limit").and_then(|v| v.as_u64()).unwrap_or(50).min(200) as usize;
            if !state.active_config.enabled {
                return RpcResponse::ok(json!({ "total": 0, "connections": [] }));
            }
            match clash_api_get_json(
                &state.active_config.core.clash_api_addr,
                &state.active_config.core.clash_api_secret,
                "/connections",
            ) {
                Ok(v) => {
                    let all = v
                        .get("connections")
                        .and_then(|c| c.as_array())
                        .cloned()
                        .unwrap_or_default();
                    let total = all.len();
                    let page: Vec<Value> = all.into_iter().skip(offset).take(limit).collect();
                    RpcResponse::ok(json!({
                        "total": total,
                        "offset": offset,
                        "limit": limit,
                        "connections": page,
                    }))
                }
                Err(e) => RpcResponse::err(e),
            }
        }

        "list_logs" => {
            let limit = req.params.get("limit").and_then(|v| v.as_u64()).unwrap_or(100).min(256) as usize;
            let lines: Vec<String> = state.logs.iter().rev().take(limit).cloned().collect();
            RpcResponse::ok(json!({ "lines": lines }))
        }

        "core_info" => RpcResponse::ok(json!(inspect_core(&state.active_config.core.binary_path))),

        other => RpcResponse::err(format!("unknown RPC method '{other}'")),
    }
}

fn req_pending_task(state: &DaemonState) -> Option<Value> {
    let id = state.pending_task_id.as_deref()?;
    state.tasks.get(id).map(|t| json!(t))
}

pub fn serve_unix_socket(
    socket_path: &Path,
    state: Arc<Mutex<DaemonState>>,
    applier: Arc<dyn RuntimeApplier>,
) -> Result<(), String> {
    if socket_path.exists() {
        let _ = std::fs::remove_file(socket_path);
    }
    if let Some(parent) = socket_path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("create socket dir failed: {e}"))?;
    }
    let listener =
        UnixListener::bind(socket_path).map_err(|e| format!("bind unix socket failed: {e}"))?;

    for incoming in listener.incoming() {
        match incoming {
            Ok(stream) => {
                let st = Arc::clone(&state);
                let ap = Arc::clone(&applier);
                std::thread::spawn(move || {
                    handle_client(stream, st, ap);
                });
            }
            Err(e) => eprintln!("unix accept error: {e}"),
        }
    }
    Ok(())
}

fn handle_client(
    mut stream: UnixStream,
    state: Arc<Mutex<DaemonState>>,
    applier: Arc<dyn RuntimeApplier>,
) {
    let mut reader = BufReader::new(match stream.try_clone() {
        Ok(s) => s,
        Err(_) => return,
    });
    let mut line = String::new();
    if reader.read_line(&mut line).is_err() || line.trim().is_empty() {
        return;
    }

    let resp = match serde_json::from_str::<RpcRequest>(&line) {
        Ok(req) => match state.lock() {
            Ok(mut guard) => dispatch_rpc(req, &mut guard, applier.as_ref()),
            Err(_) => RpcResponse::err("daemon state lock poisoned"),
        },
        Err(e) => RpcResponse::err(format!("invalid JSON-RPC request: {e}")),
    };

    if let Ok(text) = serde_json::to_string(&resp) {
        let _ = writeln!(stream, "{text}");
    }
}
