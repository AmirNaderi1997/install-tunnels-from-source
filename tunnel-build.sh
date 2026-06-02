#!/bin/bash

# Ensure the script is run as root
if [ "$EUID" -ne 0 ]; then
  echo "Please run this script as root (sudo)."
  exit 1
fi

# Function to prevent Out of Memory (OOM) errors
ensure_swap_memory() {
  # Calculate total RAM + Swap in Megabytes
  TOTAL_MEM=$(free -m | awk '/^Mem:/{print $2}')
  TOTAL_SWAP=$(free -m | awk '/^Swap:/{print $2}')
  TOTAL_AVAILABLE=$((TOTAL_MEM + TOTAL_SWAP))

  if [ "$TOTAL_AVAILABLE" -lt 2048 ]; then
    echo "⚠️ Warning: System has less than 2GB of total memory/swap (${TOTAL_AVAILABLE}MB)."
    echo "Creating a 2GB swap file to prevent OOM crashes during compilation..."
    
    if [ ! -f /swapfile ]; then
      # Use fallocate for speed, fallback to dd if the filesystem doesn't support fallocate
      fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=progress
      chmod 600 /swapfile
      mkswap /swapfile
      swapon /swapfile
      
      # Make swap persistent across reboots
      if ! grep -q "/swapfile" /etc/fstab; then
        echo "/swapfile none swap sw 0 0" >> /etc/fstab
      fi
      echo "✅ 2GB Swap file created and activated successfully!"
    else
      echo "Swap file exists but is inactive. Enabling..."
      swapon /swapfile
    fi
  else
    echo "✅ Memory check passed (${TOTAL_AVAILABLE}MB available). No OOM fixes needed."
  fi
}

# Function to install the Go compiler if it's not present
install_go_toolchain() {
  if ! command -v go &> /dev/null; then
    echo "Go toolchain not found. Installing the latest Go version..."
    apt-get update && apt-get install wget tar git build-essential -y
    GO_VERSION="1.22.1"
    wget "https://go.dev/dl/go${GO_VERSION}.linux-amd64.tar.gz" -O /tmp/go.tar.gz
    rm -rf /usr/local/go
    tar -C /usr/local -xzf /tmp/go.tar.gz
    rm /tmp/go.tar.gz
    export PATH=$PATH:/usr/local/go/bin
    echo "export PATH=\$PATH:/usr/local/go/bin" > /etc/profile.d/go.sh
    echo "✅ Go installed successfully: $(go version)"
  else
    echo "✅ Go is already installed: $(go version)"
  fi
}

echo "=========================================="
echo "  VPS Tunnel Setup (Build From Source)    "
echo "        *** OOM-Safe Edition *** "
echo "=========================================="
echo "Select the tunneling method you want to deploy:"
echo "1) iptables (Layer 4 Port Forwarding)"
echo "2) HAProxy (High-Performance TCP/UDP Proxy)"
echo "3) GOST (Compile from Source)"
echo "4) Xray (Compile from Source)"
echo "=========================================="
read -p "Enter your choice [1-4]: " CHOICE

# Common Inputs
read -p "Enter Iran VPS Port (Local Listening Port): " IRAN_PORT
read -p "Enter Foreign VPS IP Address: " FOREIGN_IP
read -p "Enter Foreign VPS Port (Destination Port): " FOREIGN_PORT

case $CHOICE in
  1)
    echo "Deploying iptables port forwarding..."
    sysctl -w net.ipv4.ip_forward=1
    sed -i '/net.ipv4.ip_forward/d' /etc/sysctl.conf
    echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
    
    iptables -t nat -A PREROUTING -p tcp --dport "$IRAN_PORT" -j DNAT --to-destination "$FOREIGN_IP:$FOREIGN_PORT"
    iptables -t nat -A PREROUTING -p udp --dport "$IRAN_PORT" -j DNAT --to-destination "$FOREIGN_IP:$FOREIGN_PORT"
    iptables -t nat -A POSTROUTING -p tcp -d "$FOREIGN_IP" --dport "$FOREIGN_PORT" -j MASQUERADE
    iptables -t nat -A POSTROUTING -p udp -d "$FOREIGN_IP" --dport "$FOREIGN_PORT" -j MASQUERADE
    
    apt-get update && apt-get install iptables-persistent -y
    iptables-save > /etc/iptables/rules.v4
    echo "iptables forwarding successfully configured!"
    ;;

  2)
    echo "Installing and deploying HAProxy..."
    apt-get update && apt-get install haproxy -y
    mv /etc/haproxy/haproxy.cfg /etc/haproxy/haproxy.cfg.bak
    
    cat <<EOF > /etc/haproxy/haproxy.cfg
global
    log /dev/log local0
    daemon

defaults
    log     global
    mode    tcp
    timeout connect 5s
    timeout client  50s
    timeout server  50s

frontend tunnel_in
    bind *:$IRAN_PORT
    default_backend tunnel_out

backend tunnel_out
    server foreign_server $FOREIGN_IP:$FOREIGN_PORT
EOF
    systemctl restart haproxy
    systemctl enable haproxy
    echo "HAProxy tunnel successfully configured!"
    ;;

  3)
    echo "Preparing to build GOST from source..."
    ensure_swap_memory
    install_go_toolchain
    
    rm -rf /tmp/gost-src
    git clone https://github.com/ginuerzh/gost.git /tmp/gost-src
    cd /tmp/gost-src/cmd/gost || exit
    echo "Compiling GOST... This may take a few minutes."
    go build -o /usr/local/bin/gost
    chmod +x /usr/local/bin/gost
    cd ~ || exit
    rm -rf /tmp/gost-src
    
    cat <<EOF > /etc/systemd/system/gost.service
[Unit]
Description=GOST Tunnel Service
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/gost -L=tcp://:$IRAN_PORT/$FOREIGN_IP:$FOREIGN_PORT -L=udp://:$IRAN_PORT/$FOREIGN_IP:$FOREIGN_PORT
Restart=always

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl start gost
    systemctl enable gost
    echo "GOST successfully built from source and deployed!"
    ;;

  4)
    echo "Preparing to build Xray from source..."
    ensure_swap_memory
    install_go_toolchain
    
    rm -rf /tmp/xray-src
    git clone https://github.com/XTLS/Xray-core.git /tmp/xray-src
    cd /tmp/xray-src/main || exit
    echo "Compiling Xray Core... This may take a few minutes."
    go build -o /usr/local/bin/xray
    chmod +x /usr/local/bin/xray
    cd ~ || exit
    rm -rf /tmp/xray-src
    
    mkdir -p /usr/local/etc/xray
    
    cat <<EOF > /usr/local/etc/xray/config.json
{
  "inbounds": [
    {
      "port": $IRAN_PORT,
      "protocol": "dokodemo-door",
      "settings": {
        "address": "$FOREIGN_IP",
        "port": $FOREIGN_PORT,
        "network": "tcp,udp"
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "settings": {}
    }
  ]
}
EOF
    
    cat <<EOF > /etc/systemd/system/xray.service
[Unit]
Description=Xray Service
Documentation=https://github.com/xtls
After=network.target nss-lookup.target

[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
EOF
    
    systemctl daemon-reload
    systemctl start xray
    systemctl enable xray
    echo "Xray Core successfully built from source and deployed!"
    ;;

  *)
    echo "Invalid option. Exiting."
    exit 1
    ;;
esac

echo "=========================================="
echo "Deployment Complete. Traffic sent to port $IRAN_PORT will now tunnel to $FOREIGN_IP:$FOREIGN_PORT."
echo "=========================================="
