{ lib, ... }:
{
  # Server Port Usage Configuration
  # This file documents and centralizes all port assignments

  options.kp2pml30.server.ports = {
    # Application Services
    backend = lib.mkOption {
      type = lib.types.int;
      default = 8001;
      description = "Backend service port (kp2pml30-moe-backend)";
    };

    forgejo = lib.mkOption {
      type = lib.types.int;
      default = 8002;
      description = "Forgejo Git service port";
    };

    coredns-https = lib.mkOption {
      type = lib.types.int;
      default = 8003;
      description = "CoreDNS HTTPS interface port";
    };

    coredns-metrics = lib.mkOption {
      type = lib.types.int;
      default = 8004;
      description = "CoreDNS Prometheus metrics, localhost";
    };

    nora = lib.mkOption {
      type = lib.types.int;
      default = 8030;
      description = "NORA package cache, localhost behind the tailnet nginx";
    };

    # Available ports for new services
    xray-main = lib.mkOption {
      type = lib.types.int;
      default = 8010;
      description = "Xray VLESS inbound port";
    };

    xray-fallback = lib.mkOption {
      type = lib.types.int;
      default = 8011;
      description = "Xray fallback proxy port";
    };

    xray-websocket = lib.mkOption {
      type = lib.types.int;
      default = 8012;
      description = "Xray websocket fallback port";
    };

    signal-proxy-port = lib.mkOption {
      type = lib.types.int;
      default = 8444;
      description = "Signal proxy TLS termination port";
    };

    headscale = lib.mkOption {
      type = lib.types.int;
      default = 8020;
      description = "Headscale HTTP control plane (behind nginx)";
    };

    headscale-grpc = lib.mkOption {
      type = lib.types.int;
      default = 8021;
      description = "Headscale gRPC (localhost admin CLI)";
    };

    headscale-metrics = lib.mkOption {
      type = lib.types.int;
      default = 8022;
      description = "Headscale Prometheus metrics";
    };

    headscale-stun = lib.mkOption {
      type = lib.types.int;
      default = 3478;
      description = "Embedded DERP STUN (UDP, public)";
    };

    tunnel-wg = lib.mkOption {
      type = lib.types.int;
      default = 51820;
      description = "vdsina <-> nanopi-m5 WireGuard (UDP, public on vdsina)";
    };

    ingress-http = lib.mkOption {
      type = lib.types.int;
      default = 8403;
      description = "nanopi-m5 nginx, reached from vdsina nginx over the tunnel";
    };

    hooks = lib.mkOption {
      type = lib.types.int;
      default = 8404;
      description = "nanopi-m5 webhook service (kp2pml30-moe-hooks), localhost behind nginx";
    };

    mail-acme = lib.mkOption {
      type = lib.types.int;
      default = 8402;
      description = "nanopi-m5 lego HTTP-01 listener, reached from vdsina nginx over the tunnel";
    };

    tailnet-acme = lib.mkOption {
      type = lib.types.int;
      default = 8405;
      description = "nanopi-m5 lego HTTP-01 listener for the tailnet-services certificate, over the tunnel";
    };

    dns-tor-socks = lib.mkOption {
      type = lib.types.int;
      default = 9150;
      description = "First of the consecutive localhost Tor SOCKS ports, 1 per CoreDNS Tor path";
    };

    ya-coder-git = lib.mkOption {
      type = lib.types.int;
      default = 8031;
      description = "ya-coder harness git server, localhost; executors reach it through ssh forwards";
    };

    dns-tor-doh = lib.mkOption {
      type = lib.types.int;
      default = 5350;
      description = "First of the consecutive localhost dnscrypt-proxy listeners, 1 per CoreDNS Tor path";
    };

    ya-coder-metrics = lib.mkOption {
      type = lib.types.int;
      default = 8033;
      description = "ya-coder harness Prometheus metrics, localhost";
    };

    embeddings = lib.mkOption {
      type = lib.types.int;
      default = 8034;
      description = "llama.cpp embeddings, localhost";
    };

    zulip = lib.mkOption {
      type = lib.types.int;
      default = 8035;
      description = "Zulip, localhost behind nginx";
    };

    grafana = lib.mkOption {
      type = lib.types.int;
      default = 8032;
      description = "Grafana, localhost behind the tailnet nginx";
    };

    prometheus = lib.mkOption {
      type = lib.types.int;
      default = 9090;
      description = "Prometheus; localhost, on vdsina its tunnel address";
    };

    prometheus-node = lib.mkOption {
      type = lib.types.int;
      default = 9100;
      description = "Prometheus node exporter, localhost";
    };
  };
}
