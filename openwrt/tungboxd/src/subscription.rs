use base64::engine::general_purpose::{STANDARD, URL_SAFE, URL_SAFE_NO_PAD};
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SubscriptionMeta {
    pub id: String,
    pub name: String,
    pub source_type: String, // url | file | text
    #[serde(default)]
    pub source_url: Option<String>,
    pub node_count: usize,
    pub updated_at: u64,
    #[serde(default)]
    pub last_error: Option<String>,
    #[serde(default)]
    pub selected_outbounds: BTreeMap<String, String>,
}

impl SubscriptionMeta {
    /// Redact query tokens / credentials in subscription URL for read views and logs.
    pub fn redacted(&self) -> Self {
        let mut copy = self.clone();
        copy.source_url = copy.source_url.as_deref().map(redact_url);
        copy
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImportPreview {
    pub format: String,
    pub node_count: usize,
    pub protocols: BTreeMap<String, usize>,
    pub skipped: Vec<SkippedEntry>,
    pub outbounds: Vec<Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SkippedEntry {
    pub name: String,
    pub reason: String,
}

#[allow(dead_code)]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RefreshResult {
    pub subscription_id: String,
    pub node_count: usize,
    pub fallback_notices: Vec<String>,
    pub used_proxy: bool,
}

pub fn redact_url(url: &str) -> String {
    if let Some((base, _query)) = url.split_once('?') {
        format!("{base}?***")
    } else {
        url.to_string()
    }
}

/// Parse sing-box JSON, Base64-encoded JSON, or Clash YAML into normalized sing-box outbounds.
/// Security boundary: only extracts supported proxy outbound definitions; never imports
/// listen addresses, file paths, or Clash API settings from untrusted subscriptions.
pub fn preview_import(raw: &str) -> Result<ImportPreview, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("subscription content is empty".to_string());
    }

    // 1. Direct sing-box JSON
    if trimmed.starts_with('{') {
        if let Ok(val) = serde_json::from_str::<Value>(trimmed) {
            return extract_singbox_outbounds(&val, "sing-box-json");
        }
    }

    // 2. Base64-encoded sing-box JSON or Clash YAML
    if let Some(decoded) = try_decode_base64(trimmed) {
        let dt = decoded.trim();
        if dt.starts_with('{') {
            if let Ok(val) = serde_json::from_str::<Value>(dt) {
                return extract_singbox_outbounds(&val, "base64-json");
            }
        }
        if let Ok(yaml_val) = serde_yaml::from_str::<Value>(dt) {
            if yaml_val.get("proxies").is_some() {
                return convert_clash_yaml(&yaml_val, "base64-clash-yaml");
            }
        }
    }

    // 3. Clash YAML
    if let Ok(yaml_val) = serde_yaml::from_str::<Value>(trimmed) {
        if yaml_val.get("proxies").is_some() {
            return convert_clash_yaml(&yaml_val, "clash-yaml");
        }
    }

    Err("unsupported subscription format (expected sing-box JSON, Base64 JSON, or Clash YAML)"
        .to_string())
}

fn try_decode_base64(input: &str) -> Option<String> {
    let compact: String = input.chars().filter(|c| !c.is_whitespace()).collect();
    for engine in [&STANDARD, &URL_SAFE, &URL_SAFE_NO_PAD] {
        if let Ok(bytes) = engine.decode(&compact) {
            if let Ok(text) = String::from_utf8(bytes) {
                return Some(text);
            }
        }
    }
    None
}

fn is_supported_proxy_type(ty: &str) -> bool {
    matches!(
        ty,
        "vmess"
            | "vless"
            | "trojan"
            | "shadowsocks"
            | "shadowtls"
            | "hysteria"
            | "hysteria2"
            | "tuic"
            | "anytls"
            | "naive"
            | "http"
            | "socks"
            | "wireguard"
    )
}

fn extract_singbox_outbounds(doc: &Value, format: &str) -> Result<ImportPreview, String> {
    let raw_outbounds = doc
        .get("outbounds")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "sing-box JSON missing 'outbounds' array".to_string())?;

    let mut outbounds = Vec::new();
    let mut protocols = BTreeMap::new();
    let mut skipped = Vec::new();

    for item in raw_outbounds {
        let Some(obj) = item.as_object() else {
            continue;
        };
        let ty = obj
            .get("type")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let tag = obj
            .get("tag")
            .and_then(|v| v.as_str())
            .unwrap_or("<unnamed>")
            .to_string();

        if matches!(ty.as_str(), "direct" | "block" | "dns" | "selector" | "urltest") {
            continue;
        }
        if !is_supported_proxy_type(&ty) {
            skipped.push(SkippedEntry {
                name: tag,
                reason: format!("unsupported outbound type '{ty}'"),
            });
            continue;
        }
        *protocols.entry(ty).or_insert(0) += 1;
        outbounds.push(item.clone());
    }

    if outbounds.is_empty() {
        return Err("no supported proxy nodes found in subscription".to_string());
    }

    Ok(ImportPreview {
        format: format.to_string(),
        node_count: outbounds.len(),
        protocols,
        skipped,
        outbounds,
    })
}

fn convert_clash_yaml(doc: &Value, format: &str) -> Result<ImportPreview, String> {
    let proxies = doc
        .get("proxies")
        .or_else(|| doc.get("Proxy"))
        .and_then(|v| v.as_array())
        .ok_or_else(|| "Clash YAML missing 'proxies' list".to_string())?;

    let global_client_fp = doc
        .get("global-client-fingerprint")
        .or_else(|| doc.get("global_client_fingerprint"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());

    let mut outbounds = Vec::new();
    let mut protocols = BTreeMap::new();
    let mut skipped = Vec::new();

    for p in proxies {
        let Some(obj) = p.as_object() else {
            continue;
        };
        let name = obj
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("<unnamed>")
            .to_string();
        let raw_type = obj
            .get("type")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_ascii_lowercase();

        match convert_clash_proxy(obj, &name, &raw_type, global_client_fp) {
            Ok((sb_type, outbound)) => {
                *protocols.entry(sb_type).or_insert(0) += 1;
                outbounds.push(outbound);
            }
            Err(reason) => skipped.push(SkippedEntry { name, reason }),
        }
    }

    if outbounds.is_empty() {
        return Err("no supported proxy nodes converted from Clash YAML".to_string());
    }

    Ok(ImportPreview {
        format: format.to_string(),
        node_count: outbounds.len(),
        protocols,
        skipped,
        outbounds,
    })
}

fn convert_clash_proxy(
    obj: &Map<String, Value>,
    name: &str,
    raw_type: &str,
    global_client_fp: Option<&str>,
) -> Result<(String, Value), String> {
    let network = obj
        .get("network")
        .and_then(|v| v.as_str())
        .unwrap_or("tcp")
        .to_ascii_lowercase();
    if matches!(network.as_str(), "xhttp" | "splithttp") {
        return Err(format!("unsupported transport '{network}'"));
    }

    let server = obj
        .get("server")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "missing server".to_string())?;
    let port = obj
        .get("port")
        .and_then(|v| v.as_u64().or_else(|| v.as_str().and_then(|s| s.parse().ok())))
        .filter(|&p| p > 0 && p <= 65535)
        .ok_or_else(|| "invalid port".to_string())?;

    let mut out = Map::new();
    out.insert("tag".to_string(), json!(name));
    out.insert("server".to_string(), json!(server));
    out.insert("server_port".to_string(), json!(port));

    let sb_type = match raw_type {
        "ss" | "shadowsocks" => {
            out.insert("type".to_string(), json!("shadowsocks"));
            if let Some(m) = get_non_empty_str(obj, &["cipher", "method"]) {
                out.insert("method".to_string(), json!(m));
            }
            if let Some(pw) = obj.get("password").and_then(|v| v.as_str()) {
                out.insert("password".to_string(), json!(pw));
            }
            if let Some(plugin) = get_non_empty_str(obj, &["plugin"]) {
                let plugin_lower = plugin.to_ascii_lowercase();
                let plugin_opts = obj.get("plugin-opts").or_else(|| obj.get("plugin_opts"));
                match plugin_lower.as_str() {
                    "obfs" | "obfs-local" | "simple-obfs" => {
                        out.insert("plugin".to_string(), json!("obfs-local"));
                        if let Some(opts) = build_ss_obfs_opts(plugin_opts) {
                            out.insert("plugin_opts".to_string(), json!(opts));
                        }
                    }
                    "v2ray-plugin" => {
                        out.insert("plugin".to_string(), json!("v2ray-plugin"));
                        if let Some(opts) = build_ss_v2ray_plugin_opts(plugin_opts) {
                            out.insert("plugin_opts".to_string(), json!(opts));
                        }
                    }
                    other => return Err(format!("unsupported shadowsocks plugin '{other}'")),
                }
            }
            if get_bool(obj, &["udp-over-tcp", "uot"]) == Some(true) {
                if let Some(ver) = get_u64(obj, &["udp-over-tcp-version"]) {
                    out.insert(
                        "udp_over_tcp".to_string(),
                        json!({ "enabled": true, "version": ver }),
                    );
                } else {
                    out.insert("udp_over_tcp".to_string(), json!(true));
                }
            }
            "shadowsocks"
        }
        "vmess" => {
            out.insert("type".to_string(), json!("vmess"));
            if let Some(uuid) = obj.get("uuid").and_then(|v| v.as_str()) {
                out.insert("uuid".to_string(), json!(uuid));
            }
            if let Some(sec) = obj.get("cipher").and_then(|v| v.as_str()) {
                out.insert("security".to_string(), json!(sec));
            }
            if let Some(aid) = get_u64(obj, &["alterId", "alter_id"]) {
                out.insert("alter_id".to_string(), json!(aid));
            }
            if let Some(gp) = get_bool(obj, &["global-padding", "global_padding"]) {
                out.insert("global_padding".to_string(), json!(gp));
            }
            if let Some(al) = get_bool(obj, &["authenticated-length", "authenticated_length"]) {
                out.insert("authenticated_length".to_string(), json!(al));
            }
            if let Some(pe) = get_non_empty_str(obj, &["packet-encoding", "packet_encoding"]) {
                out.insert("packet_encoding".to_string(), json!(pe));
            }
            "vmess"
        }
        "vless" => {
            out.insert("type".to_string(), json!("vless"));
            if let Some(uuid) = obj.get("uuid").and_then(|v| v.as_str()) {
                out.insert("uuid".to_string(), json!(uuid));
            }
            if let Some(flow) = get_non_empty_str(obj, &["flow"]) {
                out.insert("flow".to_string(), json!(flow));
            }
            let pe = get_non_empty_str(obj, &["packet-encoding", "packet_encoding"]).unwrap_or("xudp");
            out.insert("packet_encoding".to_string(), json!(pe));
            "vless"
        }
        "trojan" => {
            out.insert("type".to_string(), json!("trojan"));
            if let Some(pw) = obj.get("password").and_then(|v| v.as_str()) {
                out.insert("password".to_string(), json!(pw));
            }
            "trojan"
        }
        "hysteria2" | "hy2" => {
            out.insert("type".to_string(), json!("hysteria2"));
            if let Some(pw) = get_non_empty_str(obj, &["password", "auth"]) {
                out.insert("password".to_string(), json!(pw));
            }
            if let Some(obfs_type) = get_non_empty_str(obj, &["obfs"]) {
                let obfs_pw = get_non_empty_str(obj, &["obfs-password", "obfs_password"]).unwrap_or("");
                out.insert(
                    "obfs".to_string(),
                    json!({ "type": obfs_type, "password": obfs_pw }),
                );
            }
            if let Some(up) = parse_mbps_value(obj.get("up").or_else(|| obj.get("up_mbps"))) {
                out.insert("up_mbps".to_string(), json!(up));
            }
            if let Some(down) = parse_mbps_value(obj.get("down").or_else(|| obj.get("down_mbps"))) {
                out.insert("down_mbps".to_string(), json!(down));
            }
            if let Some(ports) = parse_port_hopping_ranges(obj.get("ports").or_else(|| obj.get("server_ports"))) {
                out.insert("server_ports".to_string(), json!(ports));
            }
            if let Some(hop) = format_duration_seconds(obj.get("hop-interval").or_else(|| obj.get("hop_interval"))) {
                out.insert("hop_interval".to_string(), json!(hop));
            }
            "hysteria2"
        }
        "hysteria" => {
            out.insert("type".to_string(), json!("hysteria"));
            if let Some(auth_str) = get_non_empty_str(obj, &["auth-str", "auth_str", "password"]) {
                out.insert("auth_str".to_string(), json!(auth_str));
            } else if let Some(auth_b64) = get_non_empty_str(obj, &["auth"]) {
                out.insert("auth".to_string(), json!(auth_b64));
            }
            if let Some(obfs) = get_non_empty_str(obj, &["obfs"]) {
                out.insert("obfs".to_string(), json!(obfs));
            }
            if let Some(up) = parse_mbps_value(obj.get("up").or_else(|| obj.get("up_mbps"))) {
                out.insert("up_mbps".to_string(), json!(up));
            }
            if let Some(down) = parse_mbps_value(obj.get("down").or_else(|| obj.get("down_mbps"))) {
                out.insert("down_mbps".to_string(), json!(down));
            }
            if let Some(ports) = parse_port_hopping_ranges(obj.get("ports").or_else(|| obj.get("server_ports"))) {
                out.insert("server_ports".to_string(), json!(ports));
            }
            if let Some(hop) = format_duration_seconds(obj.get("hop-interval").or_else(|| obj.get("hop_interval"))) {
                out.insert("hop_interval".to_string(), json!(hop));
            }
            if let Some(rwc) = get_u64(obj, &["recv-window-conn", "recv_window_conn"]) {
                out.insert("recv_window_conn".to_string(), json!(rwc));
            }
            if let Some(rw) = get_u64(obj, &["recv-window", "recv_window"]) {
                out.insert("recv_window".to_string(), json!(rw));
            }
            if get_bool(obj, &["disable-mtu-discovery", "disable_mtu_discovery"]) == Some(true) {
                out.insert("disable_mtu_discovery".to_string(), json!(true));
            }
            "hysteria"
        }
        "tuic" => {
            out.insert("type".to_string(), json!("tuic"));
            if let Some(uuid) = obj.get("uuid").and_then(|v| v.as_str()) {
                out.insert("uuid".to_string(), json!(uuid));
            }
            if let Some(pw) = obj.get("password").and_then(|v| v.as_str()) {
                out.insert("password".to_string(), json!(pw));
            }
            if let Some(cc) = get_non_empty_str(obj, &["congestion-controller", "congestion_control"]) {
                out.insert("congestion_control".to_string(), json!(cc));
            }
            if let Some(urm) = get_non_empty_str(obj, &["udp-relay-mode", "udp_relay_mode"]) {
                out.insert("udp_relay_mode".to_string(), json!(urm));
            }
            if get_bool(obj, &["reduce-rtt", "zero-rtt-handshake", "zero_rtt_handshake"]) == Some(true) {
                out.insert("zero_rtt_handshake".to_string(), json!(true));
            }
            if get_bool(obj, &["udp-over-stream", "udp_over_stream"]) == Some(true) {
                out.insert("udp_over_stream".to_string(), json!(true));
            }
            if let Some(hb) = format_duration_ms(obj.get("heartbeat-interval").or_else(|| obj.get("heartbeat"))) {
                out.insert("heartbeat".to_string(), json!(hb));
            }
            "tuic"
        }
        "anytls" => {
            out.insert("type".to_string(), json!("anytls"));
            if let Some(pw) = obj.get("password").and_then(|v| v.as_str()) {
                out.insert("password".to_string(), json!(pw));
            }
            if let Some(check) = format_duration_seconds(
                obj.get("idle-session-check-interval")
                    .or_else(|| obj.get("idle_session_check_interval")),
            ) {
                out.insert("idle_session_check_interval".to_string(), json!(check));
            }
            if let Some(timeout) = format_duration_seconds(
                obj.get("idle-session-timeout")
                    .or_else(|| obj.get("idle_session_timeout")),
            ) {
                out.insert("idle_session_timeout".to_string(), json!(timeout));
            }
            if let Some(min_idle) = get_u64(obj, &["min-idle-session", "min_idle_session"]) {
                out.insert("min_idle_session".to_string(), json!(min_idle));
            }
            "anytls"
        }
        "naive" => {
            out.insert("type".to_string(), json!("naive"));
            if let Some(u) = get_non_empty_str(obj, &["username"]) {
                out.insert("username".to_string(), json!(u));
            }
            if let Some(pw) = get_non_empty_str(obj, &["password"]) {
                out.insert("password".to_string(), json!(pw));
            }
            if let Some(c) = get_u64(obj, &["insecure-concurrency", "insecure_concurrency"]) {
                if c > 0 {
                    out.insert("insecure_concurrency".to_string(), json!(c));
                }
            }
            if get_bool(obj, &["udp-over-tcp", "udp_over_tcp"]) == Some(true) {
                out.insert("udp_over_tcp".to_string(), json!(true));
            }
            if get_bool(obj, &["quic"]) == Some(true) {
                out.insert("quic".to_string(), json!(true));
            }
            if let Some(qcc) = get_non_empty_str(obj, &["quic-congestion-control", "quic_congestion_control"]) {
                out.insert("quic_congestion_control".to_string(), json!(qcc));
            }
            if let Some(headers) = extract_string_headers(
                obj.get("extra-headers")
                    .or_else(|| obj.get("extra_headers"))
                    .or_else(|| obj.get("headers")),
            ) {
                out.insert("extra_headers".to_string(), Value::Object(headers));
            }
            "naive"
        }
        "shadowtls" => {
            out.insert("type".to_string(), json!("shadowtls"));
            if let Some(ver) = get_u64(obj, &["version"]) {
                out.insert("version".to_string(), json!(ver));
            }
            if let Some(pw) = get_non_empty_str(obj, &["password"]) {
                out.insert("password".to_string(), json!(pw));
            }
            "shadowtls"
        }
        "http" => {
            out.insert("type".to_string(), json!("http"));
            if let Some(u) = get_non_empty_str(obj, &["username"]) {
                out.insert("username".to_string(), json!(u));
            }
            if let Some(pw) = get_non_empty_str(obj, &["password"]) {
                out.insert("password".to_string(), json!(pw));
            }
            if let Some(path) = get_non_empty_str(obj, &["path"]) {
                out.insert("path".to_string(), json!(path));
            }
            if let Some(headers) = extract_string_headers(obj.get("headers")) {
                out.insert("headers".to_string(), Value::Object(headers));
            }
            "http"
        }
        "socks5" | "socks" => {
            out.insert("type".to_string(), json!("socks"));
            if let Some(u) = get_non_empty_str(obj, &["username"]) {
                out.insert("username".to_string(), json!(u));
            }
            if let Some(pw) = get_non_empty_str(obj, &["password"]) {
                out.insert("password".to_string(), json!(pw));
            }
            if let Some(ver) = get_non_empty_str(obj, &["version"]) {
                out.insert("version".to_string(), json!(ver));
            }
            if get_bool(obj, &["udp-over-tcp", "udp_over_tcp"]) == Some(true) {
                out.insert("udp_over_tcp".to_string(), json!(true));
            }
            "socks"
        }
        other => return Err(format!("unsupported Clash proxy type '{other}'")),
    };

    // Common dialer / network fields
    if !matches!(sb_type, "hysteria" | "hysteria2" | "tuic") && get_bool(obj, &["udp"]) == Some(false) {
        out.insert("network".to_string(), json!("tcp"));
    }
    if let Some(detour) = get_non_empty_str(obj, &["dialer-proxy", "dialer_proxy"]) {
        out.insert("detour".to_string(), json!(detour));
    }
    if get_bool(obj, &["tfo", "tcp-fast-open", "tcp_fast_open"]) == Some(true) {
        out.insert("tcp_fast_open".to_string(), json!(true));
    }
    if get_bool(obj, &["mptcp", "tcp-multi-path", "tcp_multi_path"]) == Some(true) {
        out.insert("tcp_multi_path".to_string(), json!(true));
    }

    apply_clash_tls_transport_and_mux(obj, sb_type, server, &network, global_client_fp, &mut out);

    Ok((sb_type.to_string(), Value::Object(out)))
}

fn apply_clash_tls_transport_and_mux(
    src: &Map<String, Value>,
    sb_type: &str,
    server: &str,
    network: &str,
    global_client_fp: Option<&str>,
    dst: &mut Map<String, Value>,
) {
    let reality_opts = src.get("reality-opts").and_then(|v| v.as_object());
    let reality_pk = reality_opts
        .and_then(|r| get_non_empty_str(r, &["public-key", "public_key"]))
        .or_else(|| get_non_empty_str(src, &["public-key", "public_key"]));

    let tls_supported = sb_type != "socks";
    let tls_mandatory = matches!(
        sb_type,
        "trojan" | "hysteria" | "hysteria2" | "tuic" | "anytls" | "naive" | "shadowtls"
    );
    let tls_enabled = tls_supported
        && (tls_mandatory
            || reality_pk.is_some()
            || get_bool(src, &["tls"]).unwrap_or(false));

    if tls_enabled {
        let mut tls = Map::new();
        tls.insert("enabled".to_string(), json!(true));
        let sni = get_non_empty_str(src, &["servername", "sni", "peer"]).unwrap_or(server);
        if !sni.is_empty() {
            tls.insert("server_name".to_string(), json!(sni));
        }
        if get_bool(src, &["skip-cert-verify", "insecure"]) == Some(true) {
            tls.insert("insecure".to_string(), json!(true));
        }
        if get_bool(src, &["disable-sni", "disable_sni"]) == Some(true) {
            tls.insert("disable_sni".to_string(), json!(true));
        }
        if let Some(alpn) = parse_alpn(src.get("alpn")) {
            tls.insert("alpn".to_string(), json!(alpn));
        } else if sb_type == "tuic" {
            tls.insert("alpn".to_string(), json!(["h3"]));
        }

        let fp = get_non_empty_str(src, &["client-fingerprint", "client_fingerprint"])
            .or_else(|| {
                get_non_empty_str(src, &["fingerprint"]).filter(|s| is_likely_utls_fingerprint(s))
            })
            .or(global_client_fp);
        if let Some(fp) = fp {
            tls.insert(
                "utls".to_string(),
                json!({ "enabled": true, "fingerprint": fp }),
            );
        }

        if let Some(pk) = reality_pk {
            let mut r = Map::new();
            r.insert("enabled".to_string(), json!(true));
            r.insert("public_key".to_string(), json!(pk));
            let sid = reality_opts
                .and_then(|ro| get_non_empty_str(ro, &["short-id", "short_id"]))
                .or_else(|| get_non_empty_str(src, &["short-id", "short_id"]));
            if let Some(sid) = sid {
                r.insert("short_id".to_string(), json!(sid));
            }
            tls.insert("reality".to_string(), Value::Object(r));
            if !tls.contains_key("utls") {
                tls.insert(
                    "utls".to_string(),
                    json!({ "enabled": true, "fingerprint": "chrome" }),
                );
            }
        }

        if let Some(ech) = src.get("ech-opts").and_then(|v| v.as_object()) {
            if get_bool(ech, &["enable", "enabled"]) == Some(true) {
                let mut ech_cfg = Map::new();
                ech_cfg.insert("enabled".to_string(), json!(true));
                if let Some(cfg) = get_non_empty_str(ech, &["config"]) {
                    ech_cfg.insert("config".to_string(), json!([cfg]));
                } else if let Some(arr) = ech.get("config").and_then(|v| v.as_array()) {
                    let cfgs: Vec<&str> = arr
                        .iter()
                        .filter_map(|v| v.as_str())
                        .filter(|s| !s.is_empty())
                        .collect();
                    if !cfgs.is_empty() {
                        ech_cfg.insert("config".to_string(), json!(cfgs));
                    }
                }
                if let Some(qsn) = get_non_empty_str(ech, &["query-server-name", "query_server_name"]) {
                    ech_cfg.insert("query_server_name".to_string(), json!(qsn));
                }
                tls.insert("ech".to_string(), Value::Object(ech_cfg));
            }
        }

        dst.insert("tls".to_string(), Value::Object(tls));
    }

    match network {
        "ws" => {
            let opts = src.get("ws-opts").and_then(|v| v.as_object());
            let is_http_upgrade = opts
                .and_then(|o| get_bool(o, &["v2ray-http-upgrade", "v2ray_http_upgrade"]))
                .unwrap_or(false);
            let path = opts
                .and_then(|o| get_non_empty_str(o, &["path"]))
                .or_else(|| get_non_empty_str(src, &["ws-path", "path"]))
                .unwrap_or("/");
            let mut headers = collect_ws_headers(opts, src);

            if is_http_upgrade {
                let mut tr = Map::new();
                tr.insert("type".to_string(), json!("httpupgrade"));
                tr.insert("path".to_string(), json!(path));
                if let Some(host) = take_host_header(&mut headers) {
                    tr.insert("host".to_string(), json!(host));
                }
                if !headers.is_empty() {
                    tr.insert("headers".to_string(), Value::Object(headers));
                }
                dst.insert("transport".to_string(), Value::Object(tr));
            } else {
                let mut tr = Map::new();
                tr.insert("type".to_string(), json!("ws"));
                tr.insert("path".to_string(), json!(path));
                if !headers.is_empty() {
                    tr.insert("headers".to_string(), Value::Object(headers));
                }
                if let Some(opts) = opts {
                    if let Some(med) = get_u64(opts, &["max-early-data", "max_early_data"]) {
                        tr.insert("max_early_data".to_string(), json!(med));
                    }
                    if let Some(edh) = get_non_empty_str(opts, &["early-data-header-name", "early_data_header_name"]) {
                        tr.insert("early_data_header_name".to_string(), json!(edh));
                    }
                }
                dst.insert("transport".to_string(), Value::Object(tr));
            }
        }
        "httpupgrade" => {
            let opts = src
                .get("httpupgrade-opts")
                .or_else(|| src.get("ws-opts"))
                .and_then(|v| v.as_object());
            let path = opts
                .and_then(|o| get_non_empty_str(o, &["path"]))
                .or_else(|| get_non_empty_str(src, &["path"]))
                .unwrap_or("/");
            let mut headers = collect_ws_headers(opts, src);
            let mut tr = Map::new();
            tr.insert("type".to_string(), json!("httpupgrade"));
            tr.insert("path".to_string(), json!(path));
            if let Some(host) = take_host_header(&mut headers) {
                tr.insert("host".to_string(), json!(host));
            }
            if !headers.is_empty() {
                tr.insert("headers".to_string(), Value::Object(headers));
            }
            dst.insert("transport".to_string(), Value::Object(tr));
        }
        "h2" | "http" => {
            let opts = src
                .get("h2-opts")
                .or_else(|| src.get("http-opts"))
                .and_then(|v| v.as_object());
            let mut tr = Map::new();
            tr.insert("type".to_string(), json!("http"));
            if let Some(opts) = opts {
                if let Some(arr) = opts.get("host").and_then(|v| v.as_array()) {
                    let hosts: Vec<&str> = arr
                        .iter()
                        .filter_map(|v| v.as_str())
                        .filter(|s| !s.is_empty())
                        .collect();
                    if !hosts.is_empty() {
                        tr.insert("host".to_string(), json!(hosts));
                    }
                } else if let Some(host) = get_non_empty_str(opts, &["host"])
                    .or_else(|| get_non_empty_str(src, &["host"]))
                {
                    tr.insert("host".to_string(), json!([host]));
                }
                if let Some(path) = first_non_empty_str(opts.get("path")) {
                    tr.insert("path".to_string(), json!(path));
                }
                if let Some(method) = get_non_empty_str(opts, &["method"]) {
                    tr.insert("method".to_string(), json!(method));
                }
                if let Some(headers) = extract_string_headers(opts.get("headers")) {
                    tr.insert("headers".to_string(), Value::Object(headers));
                }
            } else if let Some(host) = get_non_empty_str(src, &["host"]) {
                tr.insert("host".to_string(), json!([host]));
            }
            dst.insert("transport".to_string(), Value::Object(tr));
        }
        "grpc" => {
            let opts = src.get("grpc-opts").and_then(|v| v.as_object());
            let mut tr = Map::new();
            tr.insert("type".to_string(), json!("grpc"));
            let sn = opts
                .and_then(|o| get_non_empty_str(o, &["grpc-service-name", "service_name"]))
                .or_else(|| get_non_empty_str(src, &["grpc-service-name", "grpc-service"]))
                .unwrap_or("");
            tr.insert("service_name".to_string(), json!(sn));
            if let Some(opts) = opts {
                if let Some(idle) = format_duration_seconds(opts.get("idle-timeout").or_else(|| opts.get("idle_timeout"))) {
                    tr.insert("idle_timeout".to_string(), json!(idle));
                }
                if let Some(ping) = format_duration_seconds(opts.get("ping-timeout").or_else(|| opts.get("ping_timeout"))) {
                    tr.insert("ping_timeout".to_string(), json!(ping));
                }
                if get_bool(opts, &["permit-without-stream", "permit_without_stream"]) == Some(true) {
                    tr.insert("permit_without_stream".to_string(), json!(true));
                }
            }
            dst.insert("transport".to_string(), Value::Object(tr));
        }
        _ => {}
    }

    // Multiplex (smux) — TCP stream protocols only; never combine with VLESS Vision.
    let is_vless_vision = sb_type == "vless"
        && dst
            .get("flow")
            .and_then(|v| v.as_str())
            .map(|f| f.to_ascii_lowercase().contains("vision"))
            .unwrap_or(false);
    if matches!(sb_type, "vmess" | "vless" | "trojan" | "shadowsocks") && !is_vless_vision {
        if let Some(smux) = src.get("smux").and_then(|v| v.as_object()) {
            if get_bool(smux, &["enabled"]) == Some(true) {
                let mut mux = Map::new();
                mux.insert("enabled".to_string(), json!(true));
                if let Some(proto) = get_non_empty_str(smux, &["protocol"]) {
                    mux.insert("protocol".to_string(), json!(proto));
                }
                if let Some(v) = get_u64(smux, &["max-connections", "max_connections"]) {
                    mux.insert("max_connections".to_string(), json!(v));
                }
                if let Some(v) = get_u64(smux, &["min-streams", "min_streams"]) {
                    mux.insert("min_streams".to_string(), json!(v));
                }
                if let Some(v) = get_u64(smux, &["max-streams", "max_streams"]) {
                    mux.insert("max_streams".to_string(), json!(v));
                }
                if get_bool(smux, &["padding"]) == Some(true) {
                    mux.insert("padding".to_string(), json!(true));
                }
                if get_bool(smux, &["only-tcp", "only_tcp"]) == Some(true) {
                    mux.insert("only_tcp".to_string(), json!(true));
                }
                if let Some(brutal) = smux
                    .get("brutal-opts")
                    .or_else(|| smux.get("brutal"))
                    .and_then(|v| v.as_object())
                {
                    if get_bool(brutal, &["enabled"]) == Some(true) {
                        let mut b = Map::new();
                        b.insert("enabled".to_string(), json!(true));
                        if let Some(up) = parse_mbps_value(brutal.get("up")) {
                            b.insert("up_mbps".to_string(), json!(up));
                        }
                        if let Some(down) = parse_mbps_value(brutal.get("down")) {
                            b.insert("down_mbps".to_string(), json!(down));
                        }
                        mux.insert("brutal".to_string(), Value::Object(b));
                    }
                }
                dst.insert("multiplex".to_string(), Value::Object(mux));
            }
        }
    }
}

fn get_non_empty_str<'a>(obj: &'a Map<String, Value>, keys: &[&str]) -> Option<&'a str> {
    for key in keys {
        if let Some(s) = obj.get(*key).and_then(|v| v.as_str()) {
            let trimmed = s.trim();
            if !trimmed.is_empty() {
                return Some(trimmed);
            }
        }
    }
    None
}

fn first_non_empty_str(val: Option<&Value>) -> Option<&str> {
    let val = val?;
    if let Some(s) = val.as_str() {
        let trimmed = s.trim();
        if !trimmed.is_empty() {
            return Some(trimmed);
        }
    }
    if let Some(arr) = val.as_array() {
        for item in arr {
            if let Some(s) = item.as_str() {
                let trimmed = s.trim();
                if !trimmed.is_empty() {
                    return Some(trimmed);
                }
            }
        }
    }
    None
}

fn get_bool(obj: &Map<String, Value>, keys: &[&str]) -> Option<bool> {
    for key in keys {
        if let Some(val) = obj.get(*key) {
            if let Some(b) = val.as_bool() {
                return Some(b);
            }
            if let Some(s) = val.as_str() {
                match s.trim().to_ascii_lowercase().as_str() {
                    "true" => return Some(true),
                    "false" => return Some(false),
                    _ => {}
                }
            }
        }
    }
    None
}

fn get_u64(obj: &Map<String, Value>, keys: &[&str]) -> Option<u64> {
    for key in keys {
        if let Some(val) = obj.get(*key) {
            if let Some(n) = val.as_u64() {
                return Some(n);
            }
            if let Some(s) = val.as_str() {
                if let Ok(n) = s.trim().parse::<u64>() {
                    return Some(n);
                }
            }
        }
    }
    None
}

fn is_likely_utls_fingerprint(val: &str) -> bool {
    matches!(
        val.to_ascii_lowercase().as_str(),
        "chrome" | "firefox" | "safari" | "ios" | "android" | "edge" | "360" | "qq" | "random" | "randomized"
    )
}

fn parse_alpn(val: Option<&Value>) -> Option<Vec<String>> {
    let val = val?;
    if let Some(arr) = val.as_array() {
        let items: Vec<String> = arr
            .iter()
            .filter_map(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from)
            .collect();
        return if items.is_empty() { None } else { Some(items) };
    }
    if let Some(s) = val.as_str() {
        let cleaned = s.trim().trim_matches(|c| c == '[' || c == ']');
        let items: Vec<String> = cleaned
            .split(',')
            .map(|p| p.trim().trim_matches(|c| c == '"' || c == '\''))
            .filter(|p| !p.is_empty())
            .map(String::from)
            .collect();
        return if items.is_empty() { None } else { Some(items) };
    }
    None
}

fn extract_string_headers(val: Option<&Value>) -> Option<Map<String, Value>> {
    let map = val?.as_object()?;
    let mut out = Map::new();
    for (k, v) in map {
        let key = k.trim();
        if key.is_empty() {
            continue;
        }
        if let Some(s) = v.as_str() {
            if !s.is_empty() {
                out.insert(key.to_string(), json!(s));
            }
        } else if let Some(arr) = v.as_array() {
            if let Some(first) = arr.iter().filter_map(|x| x.as_str()).find(|s| !s.is_empty()) {
                out.insert(key.to_string(), json!(first));
            }
        }
    }
    if out.is_empty() { None } else { Some(out) }
}

fn collect_ws_headers(opts: Option<&Map<String, Value>>, src: &Map<String, Value>) -> Map<String, Value> {
    let mut headers = opts
        .and_then(|o| extract_string_headers(o.get("headers")))
        .or_else(|| extract_string_headers(src.get("ws-headers")))
        .unwrap_or_default();
    let has_host = headers.keys().any(|k| k.eq_ignore_ascii_case("host"));
    if !has_host {
        if let Some(host) = get_non_empty_str(src, &["host"]) {
            headers.insert("Host".to_string(), json!(host));
        }
    }
    headers
}

fn take_host_header(headers: &mut Map<String, Value>) -> Option<String> {
    let key = headers
        .keys()
        .find(|k| k.eq_ignore_ascii_case("host"))
        .cloned()?;
    headers
        .remove(&key)
        .and_then(|v| v.as_str().map(String::from))
}

fn build_ss_obfs_opts(val: Option<&Value>) -> Option<String> {
    let val = val?;
    if let Some(s) = val.as_str() {
        let trimmed = s.trim();
        return if trimmed.is_empty() { None } else { Some(trimmed.to_string()) };
    }
    let opts = val.as_object()?;
    let mut parts = Vec::new();
    if let Some(mode) = get_non_empty_str(opts, &["mode"]) {
        parts.push(format!("obfs={mode}"));
    }
    if let Some(host) = get_non_empty_str(opts, &["host"]) {
        parts.push(format!("obfs-host={host}"));
    }
    if let Some(path) = get_non_empty_str(opts, &["path"]) {
        parts.push(format!("obfs-uri={path}"));
    }
    if parts.is_empty() { None } else { Some(parts.join(";")) }
}

fn build_ss_v2ray_plugin_opts(val: Option<&Value>) -> Option<String> {
    let val = val?;
    if let Some(s) = val.as_str() {
        let trimmed = s.trim();
        return if trimmed.is_empty() { None } else { Some(trimmed.to_string()) };
    }
    let opts = val.as_object()?;
    let mut parts = Vec::new();
    let mode = get_non_empty_str(opts, &["mode"]).unwrap_or("websocket");
    parts.push(format!("mode={mode}"));
    if get_bool(opts, &["tls"]) == Some(true) {
        parts.push("tls".to_string());
    }
    if let Some(host) = get_non_empty_str(opts, &["host"]) {
        parts.push(format!("host={host}"));
    }
    if let Some(path) = get_non_empty_str(opts, &["path"]) {
        parts.push(format!("path={path}"));
    }
    if let Some(mux) = get_bool(opts, &["mux"]) {
        parts.push(format!("mux={}", if mux { 1 } else { 0 }));
    }
    if get_bool(opts, &["skip-cert-verify"]) == Some(true) {
        parts.push("insecure".to_string());
    }
    Some(parts.join(";"))
}

fn parse_port_hopping_ranges(val: Option<&Value>) -> Option<Vec<String>> {
    let val = val?;
    let mut tokens = Vec::new();
    if let Some(s) = val.as_str() {
        for part in s.split(|c| c == ',' || c == '/') {
            let trimmed = part.trim();
            if !trimmed.is_empty() {
                tokens.push(trimmed.to_string());
            }
        }
    } else if let Some(arr) = val.as_array() {
        for item in arr {
            if let Some(s) = item.as_str() {
                for part in s.split(|c| c == ',' || c == '/') {
                    let trimmed = part.trim();
                    if !trimmed.is_empty() {
                        tokens.push(trimmed.to_string());
                    }
                }
            } else if let Some(n) = item.as_u64() {
                tokens.push(n.to_string());
            }
        }
    }
    let mut ranges = Vec::new();
    for token in tokens {
        if token.contains(':') {
            ranges.push(token);
        } else if let Some((a, b)) = token.split_once('-') {
            if let (Ok(start), Ok(end)) = (a.trim().parse::<u16>(), b.trim().parse::<u16>()) {
                if start > 0 && end >= start {
                    ranges.push(format!("{start}:{end}"));
                }
            }
        } else if let Ok(p) = token.parse::<u16>() {
            if p > 0 {
                ranges.push(format!("{p}:{p}"));
            }
        }
    }
    if ranges.is_empty() { None } else { Some(ranges) }
}

fn format_duration_seconds(val: Option<&Value>) -> Option<String> {
    let val = val?;
    if let Some(n) = val.as_u64() {
        return if n > 0 { Some(format!("{n}s")) } else { None };
    }
    if let Some(s) = val.as_str() {
        let trimmed = s.trim();
        if trimmed.is_empty() {
            return None;
        }
        if let Ok(n) = trimmed.parse::<u64>() {
            return if n > 0 { Some(format!("{n}s")) } else { None };
        }
        return Some(trimmed.to_string());
    }
    None
}

fn format_duration_ms(val: Option<&Value>) -> Option<String> {
    let val = val?;
    if let Some(n) = val.as_u64() {
        if n == 0 {
            return None;
        }
        return Some(if n % 1000 == 0 {
            format!("{}s", n / 1000)
        } else {
            format!("{n}ms")
        });
    }
    if let Some(s) = val.as_str() {
        let trimmed = s.trim();
        if trimmed.is_empty() {
            return None;
        }
        if let Ok(n) = trimmed.parse::<u64>() {
            if n == 0 {
                return None;
            }
            return Some(if n % 1000 == 0 {
                format!("{}s", n / 1000)
            } else {
                format!("{n}ms")
            });
        }
        return Some(trimmed.to_string());
    }
    None
}

fn parse_mbps_value(val: Option<&Value>) -> Option<u64> {
    let val = val?;
    if let Some(n) = val.as_u64() {
        return Some(n);
    }
    if let Some(f) = val.as_f64() {
        if f >= 0.0 {
            return Some(f.round() as u64);
        }
    }
    if let Some(s) = val.as_str() {
        let lower = s.trim().to_ascii_lowercase();
        let is_gbps = lower.contains("gbps") || (lower.ends_with('g') && !lower.contains("mbps"));
        let cleaned = lower
            .replace("gbps", "")
            .replace("mbps", "")
            .replace('g', "")
            .replace('m', "");
        if let Ok(n) = cleaned.trim().parse::<f64>() {
            if n >= 0.0 {
                let mbps = if is_gbps { n * 1000.0 } else { n };
                return Some(mbps.round() as u64);
            }
        }
    }
    None
}

/// Reconcile selected outbounds after a subscription refresh:
/// keep still-existing selections; fallback vanished nodes to the group's default and record notice.
pub fn reconcile_selections(
    previous: &BTreeMap<String, String>,
    available_tags: &[String],
) -> (BTreeMap<String, String>, Vec<String>) {
    let mut updated = BTreeMap::new();
    let mut notices = Vec::new();
    let fallback = available_tags
        .first()
        .cloned()
        .unwrap_or_else(|| "direct".to_string());

    for (group, selected) in previous {
        if available_tags.iter().any(|t| t == selected) || selected == "auto" {
            updated.insert(group.clone(), selected.clone());
        } else {
            notices.push(format!(
                "group '{group}': previous node '{selected}' vanished, fell back to '{fallback}'"
            ));
            updated.insert(group.clone(), fallback.clone());
        }
    }
    (updated, notices)
}

/// Fetch remote content with proxy-first and automatic direct fallback.
pub fn fetch_url_proxy_first(
    url: &str,
    local_proxy_url: Option<&str>,
) -> Result<(String, bool), String> {
    if let Some(proxy) = local_proxy_url {
        let out = Command::new("curl")
            .args([
                "-fsSL",
                "--connect-timeout",
                "4",
                "--max-time",
                "10",
                "-A",
                "sing-box",
                "--proxy",
                proxy,
                url,
            ])
            .output();
        if let Ok(output) = out {
            if output.status.success() {
                let text = String::from_utf8_lossy(&output.stdout).to_string();
                return Ok((text, true));
            }
        }
    }

    let out = Command::new("curl")
        .args([
            "-fsSL",
            "--connect-timeout",
            "6",
            "--max-time",
            "12",
            "-A",
            "sing-box",
            url,
        ])
        .output()
        .map_err(|e| format!("curl execution failed: {e}"))?;
    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr);
        return Err(format!("拉取订阅失败: {}", stderr.trim()));
    }
    Ok((String::from_utf8_lossy(&out.stdout).to_string(), false))
}

pub fn subscription_dir(data_dir: &Path, sub_id: &str) -> PathBuf {
    data_dir.join("subscriptions").join(sub_id)
}

pub fn save_subscription(
    data_dir: &Path,
    meta: &SubscriptionMeta,
    outbounds: &[Value],
) -> Result<(), String> {
    let dir = subscription_dir(data_dir, &meta.id);
    fs::create_dir_all(&dir).map_err(|e| format!("create subscription dir failed: {e}"))?;

    let meta_json =
        serde_json::to_string_pretty(meta).map_err(|e| format!("serialize meta failed: {e}"))?;
    let nodes_json = serde_json::to_string_pretty(outbounds)
        .map_err(|e| format!("serialize outbounds failed: {e}"))?;

    let meta_tmp = dir.join("meta.json.tmp");
    let nodes_tmp = dir.join("outbounds.json.tmp");
    fs::write(&meta_tmp, meta_json).map_err(|e| format!("write meta failed: {e}"))?;
    fs::write(&nodes_tmp, nodes_json).map_err(|e| format!("write outbounds failed: {e}"))?;
    fs::rename(&meta_tmp, dir.join("meta.json")).map_err(|e| format!("commit meta failed: {e}"))?;
    fs::rename(&nodes_tmp, dir.join("outbounds.json"))
        .map_err(|e| format!("commit outbounds failed: {e}"))?;
    Ok(())
}

pub fn list_subscriptions(data_dir: &Path) -> Vec<SubscriptionMeta> {
    let root = data_dir.join("subscriptions");
    let Ok(entries) = fs::read_dir(root) else {
        return Vec::new();
    };
    let mut items = Vec::new();
    for entry in entries.flatten() {
        let meta_path = entry.path().join("meta.json");
        if let Ok(raw) = fs::read_to_string(meta_path) {
            if let Ok(meta) = serde_json::from_str::<SubscriptionMeta>(&raw) {
                items.push(meta);
            }
        }
    }
    items.sort_by(|a, b| a.name.cmp(&b.name));
    items
}

pub fn load_subscription_meta(data_dir: &Path, sub_id: &str) -> Result<SubscriptionMeta, String> {
    let path = subscription_dir(data_dir, sub_id).join("meta.json");
    let raw = fs::read_to_string(&path)
        .map_err(|e| format!("read subscription meta '{sub_id}' failed: {e}"))?;
    serde_json::from_str(&raw).map_err(|e| format!("parse meta failed: {e}"))
}

pub fn save_subscription_meta(data_dir: &Path, meta: &SubscriptionMeta) -> Result<(), String> {
    let dir = subscription_dir(data_dir, &meta.id);
    fs::create_dir_all(&dir).map_err(|e| format!("create subscription dir failed: {e}"))?;
    let meta_json =
        serde_json::to_string_pretty(meta).map_err(|e| format!("serialize meta failed: {e}"))?;
    let meta_tmp = dir.join("meta.json.tmp");
    fs::write(&meta_tmp, meta_json).map_err(|e| format!("write meta failed: {e}"))?;
    fs::rename(&meta_tmp, dir.join("meta.json")).map_err(|e| format!("commit meta failed: {e}"))?;
    Ok(())
}

pub fn delete_subscription(data_dir: &Path, sub_id: &str) -> Result<(), String> {
    let dir = subscription_dir(data_dir, sub_id);
    if !dir.exists() {
        return Err(format!("subscription '{sub_id}' not found"));
    }
    fs::remove_dir_all(&dir).map_err(|e| format!("delete subscription failed: {e}"))
}

pub fn load_subscription_outbounds(data_dir: &Path, sub_id: &str) -> Result<Vec<Value>, String> {
    let path = subscription_dir(data_dir, sub_id).join("outbounds.json");
    let raw = fs::read_to_string(&path)
        .map_err(|e| format!("read subscription outbounds '{sub_id}' failed: {e}"))?;
    serde_json::from_str(&raw).map_err(|e| format!("parse outbounds failed: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clash_yaml_preserves_utls_reality_hy2_tuic_ss_and_transports() {
        let yaml = r#"
global-client-fingerprint: safari
proxies:
  - name: Trojan-Node
    type: trojan
    server: tr.example.com
    port: 443
    password: secret
    sni: sni.example.com
    alpn: [h2, http/1.1]
    udp: false
    dialer-proxy: Relay
  - name: VLESS-Reality
    type: vless
    server: r.example.com
    port: 443
    uuid: 11111111-1111-1111-1111-111111111111
    flow: xtls-rprx-vision
    reality-opts:
      public-key: pk123
      short-id: ab12
    smux:
      enabled: true
  - name: Hy2-Node
    type: hysteria2
    server: hy2.example.com
    port: 443
    ports: 20000-30000
    hop-interval: 20
    password: pw
    obfs: salamander
    obfs-password: opw
    up: 100 Mbps
    down: 1 Gbps
  - name: TUIC-Node
    type: tuic
    server: tuic.example.com
    port: 443
    uuid: 22222222-2222-2222-2222-222222222222
    password: pw
    congestion-controller: bbr
    udp-relay-mode: quic
    reduce-rtt: true
    heartbeat-interval: 10000
  - name: SS-Obfs
    type: ss
    server: ss.example.com
    port: 8388
    cipher: aes-256-gcm
    password: pw
    plugin: obfs
    plugin-opts:
      mode: tls
      host: apple.com
    udp-over-tcp: true
  - name: VMess-Upgrade
    type: vmess
    server: vm.example.com
    port: 443
    uuid: 33333333-3333-3333-3333-333333333333
    network: ws
    ws-opts:
      path: /up
      v2ray-http-upgrade: true
      headers:
        Host: up.example.com
        User-Agent: TestUA
  - name: VLESS-XHTTP
    type: vless
    server: x.example.com
    port: 443
    uuid: 44444444-4444-4444-4444-444444444444
    network: xhttp
"#;

        let preview = preview_import(yaml).expect("should parse clash yaml");
        assert_eq!(preview.node_count, 6);
        assert_eq!(preview.skipped.len(), 1);
        assert!(preview.skipped[0].reason.contains("xhttp"));

        // Trojan
        let trojan = &preview.outbounds[0];
        assert_eq!(trojan["network"], "tcp");
        assert_eq!(trojan["detour"], "Relay");
        assert_eq!(trojan["tls"]["enabled"], true);
        assert_eq!(trojan["tls"]["server_name"], "sni.example.com");
        assert_eq!(trojan["tls"]["alpn"], json!(["h2", "http/1.1"]));
        assert_eq!(trojan["tls"]["utls"]["fingerprint"], "safari");

        // VLESS Reality + Vision smux guard
        let reality = &preview.outbounds[1];
        assert_eq!(reality["packet_encoding"], "xudp");
        assert_eq!(reality["tls"]["enabled"], true);
        assert_eq!(reality["tls"]["reality"]["public_key"], "pk123");
        assert_eq!(reality["tls"]["utls"]["fingerprint"], "safari");
        assert!(reality.get("multiplex").is_none());

        // Hy2
        let hy2 = &preview.outbounds[2];
        assert_eq!(hy2["obfs"]["type"], "salamander");
        assert_eq!(hy2["obfs"]["password"], "opw");
        assert_eq!(hy2["up_mbps"], 100);
        assert_eq!(hy2["down_mbps"], 1000);
        assert_eq!(hy2["server_ports"], json!(["20000:30000"]));
        assert_eq!(hy2["hop_interval"], "20s");

        // TUIC
        let tuic = &preview.outbounds[3];
        assert_eq!(tuic["congestion_control"], "bbr");
        assert_eq!(tuic["udp_relay_mode"], "quic");
        assert_eq!(tuic["zero_rtt_handshake"], true);
        assert_eq!(tuic["heartbeat"], "10s");
        assert_eq!(tuic["tls"]["alpn"], json!(["h3"]));

        // SS obfs
        let ss = &preview.outbounds[4];
        assert_eq!(ss["plugin"], "obfs-local");
        assert_eq!(ss["plugin_opts"], "obfs=tls;obfs-host=apple.com");
        assert_eq!(ss["udp_over_tcp"], true);

        // WS v2ray-http-upgrade -> httpupgrade
        let vm = &preview.outbounds[5];
        assert_eq!(vm["transport"]["type"], "httpupgrade");
        assert_eq!(vm["transport"]["path"], "/up");
        assert_eq!(vm["transport"]["host"], "up.example.com");
        assert_eq!(vm["transport"]["headers"]["User-Agent"], "TestUA");
    }
}
