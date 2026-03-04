#!/bin/bash

# dnstt Server Setup Script
# Supports Fedora, Rocky, CentOS, Debian, Ubuntu

set -e
set -o pipefail

# Check if running as root for interactive mode
if [[ $EUID -ne 0 && "${1:-}" != "api" ]]; then
    echo -e "\033[0;31m[ERROR]\033[0m This script must be run as root"
    exit 1
fi

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Global variables
DNSTT_BASE_URL="https://dnstt.network"
SCRIPT_URL="https://raw.githubusercontent.com/bugfloyd/dnstt-deploy/main/dnstt-deploy.sh"
INSTALL_DIR="/usr/local/bin"
CONFIG_DIR="/etc/dnstt"
SYSTEMD_DIR="/etc/systemd/system"
DNSTT_PORT="5300"
DNSTT_USER="dnstt"
CONFIG_FILE="${CONFIG_DIR}/dnstt-server.conf"
RUNTIME_ENV_FILE="${CONFIG_DIR}/dnstt-runtime.env"
STATE_DIR="/var/lib/dnstt"
SCRIPT_INSTALL_PATH="/usr/local/bin/dnstt-deploy"
NETWORK_PROFILE="balanced"
MTU_CANDIDATES=""
ADAPTIVE_MTU="true"
VLESS_PORT="21080"
VLESS_UUID=""
VLESS_CONFIG_DIR="${CONFIG_DIR}/xray"
VLESS_CONFIG_FILE="${VLESS_CONFIG_DIR}/config.json"
XRAY_INSTALL_SCRIPT_URL="https://raw.githubusercontent.com/XTLS/Xray-install/main/install-release.sh"
XRAY_SERVICE_NAME="oreyzon-xray"
CURRENT_SCRIPT_PATH=""

# Global variable to track if update is available
UPDATE_AVAILABLE=false
API_MODE=false
API_RESPONDED=false
VLESS_LAST_ERROR_CODE=""

api_exit_trap() {
    local rc=$?
    if [[ "$API_MODE" == "true" && "$API_RESPONDED" != "true" ]]; then
        if [[ $rc -eq 0 ]]; then
            printf '{"ok":true,"code":"OK","message":"completed","data":{}}\n'
        else
            printf '{"ok":false,"code":"UNHANDLED_ERROR","message":"command failed with exit code %s","data":{}}\n' "$rc"
        fi
    fi
    return $rc
}
trap 'api_exit_trap' EXIT

resolve_current_script_path() {
    local source_path="$0"

    if command -v realpath >/dev/null 2>&1; then
        CURRENT_SCRIPT_PATH=$(realpath "$source_path" 2>/dev/null || echo "$source_path")
    elif command -v readlink >/dev/null 2>&1; then
        CURRENT_SCRIPT_PATH=$(readlink -f "$source_path" 2>/dev/null || echo "$source_path")
    else
        CURRENT_SCRIPT_PATH="$source_path"
    fi
}

# Function to install/update the script itself
install_script() {
    print_status "Installing/updating dnstt-deploy script..."

    # Download the latest version
    local temp_script="/tmp/dnstt-deploy-new.sh"
    if ! curl -fLsS "$SCRIPT_URL" -o "$temp_script"; then
        print_error "Failed to download install script from $SCRIPT_URL"
        return 1
    fi

    # Make it executable
    chmod +x "$temp_script"

    # Check if we're updating an existing installation
    if [ -f "$SCRIPT_INSTALL_PATH" ]; then
        # Compare checksums to see if update is needed
        local current_checksum
        local new_checksum
        current_checksum=$(sha256sum "$SCRIPT_INSTALL_PATH" | cut -d' ' -f1)
        new_checksum=$(sha256sum "$temp_script" | cut -d' ' -f1)

        if [ "$current_checksum" = "$new_checksum" ]; then
            print_status "Script is already up to date"
            rm "$temp_script"
            return 0
        else
            print_status "Updating existing script installation..."
        fi
    else
        print_status "Installing script for the first time..."
    fi

    # Copy to installation directory
    cp "$temp_script" "$SCRIPT_INSTALL_PATH"
    rm "$temp_script"

    print_status "Script installed to $SCRIPT_INSTALL_PATH"
    print_status "You can now run 'dnstt-deploy' from anywhere"
}

# Function to handle manual update
update_script() {
    print_status "Checking for script updates..."

    local temp_script="/tmp/dnstt-deploy-latest.sh"
    if ! curl -fLsS "$SCRIPT_URL" -o "$temp_script"; then
        print_error "Failed to download latest version"
        return 1
    fi

    local current_checksum
    local latest_checksum
    if [ ! -f "$SCRIPT_INSTALL_PATH" ]; then
        print_error "Installed script not found at $SCRIPT_INSTALL_PATH"
        rm -f "$temp_script"
        return 1
    fi

    current_checksum=$(sha256sum "$SCRIPT_INSTALL_PATH" | cut -d' ' -f1)
    latest_checksum=$(sha256sum "$temp_script" | cut -d' ' -f1)

    if [ "$current_checksum" = "$latest_checksum" ]; then
        print_status "You are already running the latest version"
        rm "$temp_script"
        return 0
    fi

    print_status "New version available! Updating..."
    chmod +x "$temp_script"
    cp "$temp_script" "$SCRIPT_INSTALL_PATH"
    rm "$temp_script"
    print_status "Script updated successfully!"
    print_status "Restarting with new version..."

    # Restart the script with the new version immediately
    exec "$SCRIPT_INSTALL_PATH"
}

# Function to show main menu
show_menu() {
    echo ""
    print_status "dnstt Server Management"
    print_status "======================="

    # Show update notification if available
    if [ "$UPDATE_AVAILABLE" = true ]; then
        echo -e "${YELLOW}[UPDATE AVAILABLE]${NC} A new version of this script is available!"
        echo -e "${YELLOW}                  ${NC} Use option 2 to update to the latest version."
        echo ""
    fi

    echo "1) Install/Reconfigure dnstt server"
    echo "2) Update dnstt-deploy script"
    echo "3) Check service status"
    echo "4) View service logs"
    echo "5) Show configuration info"
    echo "0) Exit"
    echo ""
    print_question "Please select an option (0-5): "
}

# Function to handle menu selection
handle_menu() {
    while true; do
        show_menu
        read -r choice

        case $choice in
            1)
                print_status "Starting dnstt server installation/reconfiguration..."
                return 0  # Continue with main installation
                ;;
            2)
                update_script
                ;;
            3)
                if systemctl is-active --quiet dnstt-server; then
                    print_status "dnstt-server service is running"
                    systemctl status dnstt-server --no-pager -l || true
                else
                    print_warning "dnstt-server service is not running"
                    systemctl status dnstt-server --no-pager -l || true
                fi
                ;;
            4)
                print_status "Showing dnstt-server logs (Press Ctrl+C to exit)..."
                journalctl -u dnstt-server -f
                ;;
            5)
                show_configuration_info
                ;;
            0)
                print_status "Goodbye!"
                exit 0
                ;;
            *)
                print_error "Invalid choice. Please enter 0-5."
                ;;
        esac

        if [ "$choice" != "4" ]; then
            echo ""
            print_question "Press Enter to continue..."
            read -r
        fi
    done
}

# Function to show configuration information
show_configuration_info() {
    print_status "Current Configuration Information"
    print_status "================================"

    # Check if configuration file exists
    if [ ! -f "$CONFIG_FILE" ]; then
        print_warning "No configuration found. Please install/configure dnstt server first."
        return 1
    fi

    # Load existing configuration
    if ! load_existing_config; then
        print_error "Failed to load configuration from $CONFIG_FILE"
        return 1
    fi

    # Check if service is running
    local service_status
    if systemctl is-active --quiet dnstt-server; then
        service_status="${GREEN}Running${NC}"
    else
        service_status="${RED}Stopped${NC}"
    fi

    echo ""
    echo -e "${BLUE}Configuration Details:${NC}"
    echo -e "  Nameserver subdomain: ${YELLOW}$NS_SUBDOMAIN${NC}"
    echo -e "  Network profile: ${YELLOW}${NETWORK_PROFILE:-balanced}${NC}"
    echo -e "  MTU: ${YELLOW}$MTU_VALUE${NC}"
    echo -e "  Adaptive MTU: ${YELLOW}${ADAPTIVE_MTU:-true}${NC}"
    echo -e "  MTU candidates: ${YELLOW}${MTU_CANDIDATES:-auto}${NC}"
    echo -e "  Tunnel mode: ${YELLOW}$TUNNEL_MODE${NC}"
    if [[ "$TUNNEL_MODE" == "vless" ]]; then
        echo -e "  VLESS port: ${YELLOW}${VLESS_PORT:-21080}${NC}"
        echo -e "  VLESS UUID: ${YELLOW}${VLESS_UUID:-auto}${NC}"
    fi
    echo -e "  Service user: ${YELLOW}$DNSTT_USER${NC}"
    echo -e "  Listen port: ${YELLOW}$DNSTT_PORT${NC} (DNS traffic redirected from port 53)"
    echo -e "  Service status: $service_status"
    echo ""

    # Show public key if it exists
    if [ -f "$PUBLIC_KEY_FILE" ]; then
        echo -e "${BLUE}Public Key Content:${NC}"
        echo -e "${YELLOW}$(cat "$PUBLIC_KEY_FILE")${NC}"
        echo ""
    else
        print_warning "Public key file not found: $PUBLIC_KEY_FILE"
    fi

    echo -e "${BLUE}Management Commands:${NC}"
    echo -e "  Run menu:           ${YELLOW}dnstt-deploy${NC}"
    echo -e "  Start service:      ${YELLOW}systemctl start dnstt-server${NC}"
    echo -e "  Stop service:       ${YELLOW}systemctl stop dnstt-server${NC}"
    echo -e "  Service status:     ${YELLOW}systemctl status dnstt-server${NC}"
    echo -e "  View logs:          ${YELLOW}journalctl -u dnstt-server -f${NC}"
    echo -e "  Health timer:       ${YELLOW}systemctl status dnstt-healthcheck.timer${NC}"
    echo -e "  Adaptive state:     ${YELLOW}cat ${STATE_DIR}/adaptive-mtu.state${NC}"

    # Show SOCKS info if applicable
    if [ "$TUNNEL_MODE" = "socks" ]; then
        echo ""
        echo -e "${BLUE}SOCKS Proxy Information:${NC}"
        echo -e "SOCKS proxy is running on ${YELLOW}127.0.0.1:1080${NC}"
        echo -e "${BLUE}Dante service commands:${NC}"
        echo -e "  Status:  ${YELLOW}systemctl status danted${NC}"
        echo -e "  Stop:    ${YELLOW}systemctl stop danted${NC}"
        echo -e "  Start:   ${YELLOW}systemctl start danted${NC}"
        echo -e "  Logs:    ${YELLOW}journalctl -u danted -f${NC}"
    elif [ "$TUNNEL_MODE" = "vless" ]; then
        echo ""
        echo -e "${BLUE}VLESS Information:${NC}"
        echo -e "VLESS inbound is running on ${YELLOW}127.0.0.1:${VLESS_PORT}${NC}"
        echo -e "UUID: ${YELLOW}${VLESS_UUID}${NC}"
        echo -e "${BLUE}Xray service commands:${NC}"
        echo -e "  Status:  ${YELLOW}systemctl status ${XRAY_SERVICE_NAME}${NC}"
        echo -e "  Stop:    ${YELLOW}systemctl stop ${XRAY_SERVICE_NAME}${NC}"
        echo -e "  Start:   ${YELLOW}systemctl start ${XRAY_SERVICE_NAME}${NC}"
        echo -e "  Logs:    ${YELLOW}journalctl -u ${XRAY_SERVICE_NAME} -f${NC}"
    fi

    echo ""
}
check_for_updates() {
    # Only check for updates if we're running from the installed location
    if [ "$CURRENT_SCRIPT_PATH" = "$SCRIPT_INSTALL_PATH" ]; then
        print_status "Checking for script updates..."

        local temp_script="/tmp/dnstt-deploy-latest.sh"
        if curl -fLsS "$SCRIPT_URL" -o "$temp_script" 2>/dev/null; then
            local current_checksum
            local latest_checksum
            if [ ! -f "$SCRIPT_INSTALL_PATH" ]; then
                print_warning "Installed script not found at $SCRIPT_INSTALL_PATH"
                rm -f "$temp_script"
                return 0
            fi

            current_checksum=$(sha256sum "$SCRIPT_INSTALL_PATH" | cut -d' ' -f1)
            latest_checksum=$(sha256sum "$temp_script" | cut -d' ' -f1)

            if [ "$current_checksum" != "$latest_checksum" ]; then
                UPDATE_AVAILABLE=true
                print_warning "New version available! Use menu option 2 to update."
            else
                print_status "Script is up to date"
            fi
            rm "$temp_script"
        else
            print_warning "Could not check for updates (network issue)"
        fi
    fi
}

# Function to load existing configuration
load_existing_config() {
    if [ -f "$CONFIG_FILE" ]; then
        print_status "Loading existing configuration..."
        NS_SUBDOMAIN=$(read_config_value "NS_SUBDOMAIN")
        MTU_VALUE=$(read_config_value "MTU_VALUE")
        TUNNEL_MODE=$(read_config_value "TUNNEL_MODE")
        NETWORK_PROFILE=$(read_config_value "NETWORK_PROFILE")
        ADAPTIVE_MTU=$(read_config_value "ADAPTIVE_MTU")
        MTU_CANDIDATES=$(read_config_value "MTU_CANDIDATES")
        PRIVATE_KEY_FILE=$(read_config_value "PRIVATE_KEY_FILE")
        PUBLIC_KEY_FILE=$(read_config_value "PUBLIC_KEY_FILE")
        VLESS_PORT=$(read_config_value "VLESS_PORT")
        VLESS_UUID=$(read_config_value "VLESS_UUID")
        [[ -z "$VLESS_PORT" ]] && VLESS_PORT="21080"
        return 0
    fi
    return 1
}

# Function to save configuration
save_config() {
    print_status "Saving configuration..."

    local esc_ns_subdomain
    local esc_mtu
    local esc_tunnel
    local esc_profile
    local esc_adaptive
    local esc_mtu_candidates
    local esc_private_key
    local esc_public_key
    local esc_vless_port
    local esc_vless_uuid

    esc_ns_subdomain=$(escape_config_value "$NS_SUBDOMAIN")
    esc_mtu=$(escape_config_value "$MTU_VALUE")
    esc_tunnel=$(escape_config_value "$TUNNEL_MODE")
    esc_profile=$(escape_config_value "$NETWORK_PROFILE")
    esc_adaptive=$(escape_config_value "${ADAPTIVE_MTU:-true}")
    esc_mtu_candidates=$(escape_config_value "$MTU_CANDIDATES")
    esc_private_key=$(escape_config_value "$PRIVATE_KEY_FILE")
    esc_public_key=$(escape_config_value "$PUBLIC_KEY_FILE")
    esc_vless_port=$(escape_config_value "${VLESS_PORT:-21080}")
    esc_vless_uuid=$(escape_config_value "$VLESS_UUID")

    cat > "$CONFIG_FILE" << EOF
# dnstt Server Configuration
# Generated on $(date)

NS_SUBDOMAIN="$esc_ns_subdomain"
MTU_VALUE="$esc_mtu"
TUNNEL_MODE="$esc_tunnel"
NETWORK_PROFILE="$esc_profile"
ADAPTIVE_MTU="$esc_adaptive"
MTU_CANDIDATES="$esc_mtu_candidates"
PRIVATE_KEY_FILE="$esc_private_key"
PUBLIC_KEY_FILE="$esc_public_key"
VLESS_PORT="$esc_vless_port"
VLESS_UUID="$esc_vless_uuid"
EOF

    chmod 640 "$CONFIG_FILE"
    chown root:"$DNSTT_USER" "$CONFIG_FILE"
    print_status "Configuration saved to $CONFIG_FILE"
}

print_status() {
    if [ "$API_MODE" = true ]; then
        echo -e "[INFO] $1" >&2
    else
        echo -e "${GREEN}[INFO]${NC} $1"
    fi
}

print_warning() {
    if [ "$API_MODE" = true ]; then
        echo -e "[WARNING] $1" >&2
    else
        echo -e "${YELLOW}[WARNING]${NC} $1"
    fi
}

print_error() {
    if [ "$API_MODE" = true ]; then
        echo -e "[ERROR] $1" >&2
    else
        echo -e "${RED}[ERROR]${NC} $1"
    fi
}

print_question() {
    if [ "$API_MODE" = true ]; then
        echo -ne "[QUESTION] $1" >&2
    else
        echo -ne "${BLUE}[QUESTION]${NC} $1"
    fi
}

# Function to print success box without [INFO] prefix
print_success_box() {
    local border_color='\033[1;32m'  # Bright green
    local text_color='\033[1;37m'    # Bright white text
    local key_color='\033[1;33m'     # Yellow for key
    local header_color='\033[1;36m'  # Cyan for headers
    local reset='\033[0m'

    echo ""
    # Top border
    echo -e "${border_color}+================================================================================${reset}"
    echo -e "${border_color}|                          SETUP COMPLETED SUCCESSFULLY!                       |${reset}"
    echo -e "${border_color}+================================================================================${reset}"
    echo ""

    # Configuration Details
    echo -e "${header_color}Configuration Details:${reset}"
    echo -e "  ${text_color}Nameserver subdomain: $NS_SUBDOMAIN${reset}"
    echo -e "  ${text_color}Network profile: ${NETWORK_PROFILE:-balanced}${reset}"
    echo -e "  ${text_color}MTU: $MTU_VALUE${reset}"
    echo -e "  ${text_color}Adaptive MTU: ${ADAPTIVE_MTU:-true}${reset}"
    echo -e "  ${text_color}MTU candidates: ${MTU_CANDIDATES:-auto}${reset}"
    echo -e "  ${text_color}Tunnel mode: $TUNNEL_MODE${reset}"
    if [[ "$TUNNEL_MODE" == "vless" ]]; then
        echo -e "  ${text_color}VLESS port: ${VLESS_PORT:-21080}${reset}"
        echo -e "  ${text_color}VLESS UUID: ${VLESS_UUID:-auto}${reset}"
    fi
    echo -e "  ${text_color}Service user: $DNSTT_USER${reset}"
    echo -e "  ${text_color}Listen port: $DNSTT_PORT (DNS traffic redirected from port 53)${reset}"
    echo ""

    # Public Key
    echo -e "${header_color}Public Key Content:${reset}"
    local pub_key_content
    pub_key_content=$(cat "$PUBLIC_KEY_FILE")
    echo -e "${key_color}$pub_key_content${reset}"
    echo ""

    # Script Location
    echo -e "${text_color}Script installed at: $SCRIPT_INSTALL_PATH${reset}"
    echo ""

    # Management Commands
    echo -e "${header_color}Management Commands:${reset}"
    echo -e "  ${text_color}Run menu:           dnstt-deploy${reset}"
    echo -e "  ${text_color}Start service:      systemctl start dnstt-server${reset}"
    echo -e "  ${text_color}Stop service:       systemctl stop dnstt-server${reset}"
    echo -e "  ${text_color}Service status:     systemctl status dnstt-server${reset}"
    echo -e "  ${text_color}View logs:          journalctl -u dnstt-server -f${reset}"
    echo -e "  ${text_color}Health timer:       systemctl status dnstt-healthcheck.timer${reset}"
    echo -e "  ${text_color}Adaptive state:     cat ${STATE_DIR}/adaptive-mtu.state${reset}"

    # SOCKS info if applicable
    if [ "$TUNNEL_MODE" = "socks" ]; then
        echo ""
        echo -e "${header_color}SOCKS Proxy Information:${reset}"
        echo -e "${text_color}SOCKS proxy is running on 127.0.0.1:1080${reset}"
        echo -e "${text_color}Dante service commands:${reset}"
        echo -e "  ${text_color}Status:  systemctl status danted${reset}"
        echo -e "  ${text_color}Stop:    systemctl stop danted${reset}"
        echo -e "  ${text_color}Start:   systemctl start danted${reset}"
        echo -e "  ${text_color}Logs:    journalctl -u danted -f${reset}"
    elif [ "$TUNNEL_MODE" = "vless" ]; then
        echo ""
        echo -e "${header_color}VLESS Information:${reset}"
        echo -e "${text_color}VLESS inbound: 127.0.0.1:${VLESS_PORT}${reset}"
        echo -e "${text_color}UUID: ${VLESS_UUID}${reset}"
        echo -e "  ${text_color}Status:  systemctl status ${XRAY_SERVICE_NAME}${reset}"
        echo -e "  ${text_color}Stop:    systemctl stop ${XRAY_SERVICE_NAME}${reset}"
        echo -e "  ${text_color}Start:   systemctl start ${XRAY_SERVICE_NAME}${reset}"
        echo -e "  ${text_color}Logs:    journalctl -u ${XRAY_SERVICE_NAME} -f${reset}"
    fi

    # Bottom border
    echo ""
    echo -e "${border_color}+================================================================================${reset}"
    echo ""
}

# Function to print info lines without [INFO] prefix for final display
print_info_line() {
    local text_color='\033[1;37m'    # Bright white
    local reset='\033[0m'
    echo -e "${text_color}$1${reset}"
}

# Function to print section headers in final display
print_section_header() {
    local header_color='\033[1;36m'  # Bright cyan
    local reset='\033[0m'
    echo -e "${header_color}$1${reset}"
}

# Function to detect OS and package manager
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS=$NAME
    else
        print_error "Cannot detect OS"
        exit 1
    fi

    # Determine package manager
    if command -v dnf &> /dev/null; then
        PKG_MANAGER="dnf"
    elif command -v yum &> /dev/null; then
        PKG_MANAGER="yum"
    elif command -v apt &> /dev/null; then
        PKG_MANAGER="apt"
    else
        print_error "Unsupported package manager"
        exit 1
    fi

    print_status "Detected OS: $OS"
    print_status "Package manager: $PKG_MANAGER"
}

# Function to detect architecture
detect_arch() {
    local arch
    arch=$(uname -m)
    case $arch in
        x86_64)
            ARCH="amd64"
            ;;
        aarch64|arm64)
            ARCH="arm64"
            ;;
        armv7l|armv6l)
            ARCH="arm"
            ;;
        i386|i686)
            ARCH="386"
            ;;
        *)
            print_error "Unsupported architecture: $arch"
            exit 1
            ;;
    esac
    print_status "Detected architecture: $ARCH"
}

# Function to check and install required tools
check_required_tools() {
    print_status "Checking required tools..."

    local required_tools=("curl" "ip" "ss" "sha256sum")
    local missing_tools=()

    # Check which tools are missing
    for tool in "${required_tools[@]}"; do
        if ! command -v "$tool" &> /dev/null; then
            missing_tools+=("$tool")
        fi
    done

    if [ ${#missing_tools[@]} -gt 0 ]; then
        print_status "Installing missing tools: ${missing_tools[*]}"
        install_dependencies "${missing_tools[@]}"
    else
        print_status "All required tools are available"
    fi

    # Ensure iptables is available because firewall setup depends on it
    if ! command -v "iptables" &> /dev/null; then
        print_status "iptables not found, installing..."
        install_dependencies "iptables"
    fi

    # Verify iptables installation after potential installation
    verify_iptables_installation
}

# Function to verify iptables installation and capabilities
verify_iptables_installation() {
    print_status "Verifying iptables installation..."

    if ! command -v iptables &> /dev/null; then
        print_error "iptables is not available after installation attempt"
        exit 1
    fi

    # Check if ip6tables is available (should be part of iptables package)
    if command -v ip6tables &> /dev/null; then
        print_status "Both iptables and ip6tables are available"
    else
        print_warning "ip6tables not found, IPv6 rules will be skipped"
    fi

    # Check if IPv6 is supported on the system
    if [ -f /proc/net/if_inet6 ]; then
        print_status "IPv6 support detected"
    else
        print_warning "IPv6 not supported on this system"
    fi
}

# Function to install dependencies
install_dependencies() {
    local tools=("$@")
    print_status "Installing dependencies: ${tools[*]}"

    # Safety check for PKG_MANAGER
    if [[ -z "$PKG_MANAGER" ]]; then
        print_error "Package manager not detected. Make sure detect_os() is called first."
        exit 1
    fi

    case $PKG_MANAGER in
        dnf|yum)
            # For RHEL-based systems
            local packages_to_install=()

            for tool in "${tools[@]}"; do
                case $tool in
                    "iptables")
                        packages_to_install+=("iptables" "iptables-services")
                        ;;
                    "ip"|"ss")
                        packages_to_install+=("iproute")
                        ;;
                    "sha256sum")
                        packages_to_install+=("coreutils")
                        ;;
                    *)
                        packages_to_install+=("$tool")
                        ;;
                esac
            done

            if ! $PKG_MANAGER install -y "${packages_to_install[@]}"; then
                print_error "Failed to install packages: ${packages_to_install[*]}"
                exit 1
            fi
            ;;
        apt)
            # For Debian-based systems
            if ! apt update; then
                print_error "Failed to update package lists"
                exit 1
            fi

            local packages_to_install=()

            for tool in "${tools[@]}"; do
                case $tool in
                    "iptables")
                        # iptables package includes both iptables and ip6tables
                        packages_to_install+=("iptables" "iptables-persistent")
                        ;;
                    "ip"|"ss")
                        packages_to_install+=("iproute2")
                        ;;
                    "sha256sum")
                        packages_to_install+=("coreutils")
                        ;;
                    *)
                        packages_to_install+=("$tool")
                        ;;
                esac
            done

            if ! apt install -y "${packages_to_install[@]}"; then
                print_error "Failed to install packages: ${packages_to_install[*]}"
                exit 1
            fi
            ;;
        *)
            print_error "Unsupported package manager: $PKG_MANAGER"
            exit 1
            ;;
    esac

    print_status "Dependencies installed successfully"
}

# Validate MTU to keep DNS payload size in a safer range for restrictive resolvers.
validate_mtu() {
    local mtu="$1"

    if ! [[ "$mtu" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    if (( mtu < 512 || mtu > 1232 )); then
        return 1
    fi

    return 0
}

get_mtu_candidates_by_profile() {
    local profile="$1"

    case "$profile" in
        stable)
            echo "1232 1220 1160 1100 1024 960 896 768 640 576 512"
            ;;
        balanced)
            echo "1220 1160 1100 1024 960 896 768 640 576 512"
            ;;
        lossy)
            echo "1024 960 896 768 640 576 512"
            ;;
        iran-optimized)
            echo "1100 1024 960 896 768 640 576 512"
            ;;
        *)
            echo "1100 1024 960 896 768 640 576 512"
            ;;
    esac
}

build_mtu_candidates() {
    local selected_mtu="$1"
    local profile="$2"
    local base_candidates
    local result="$selected_mtu"
    local mtu

    base_candidates=$(get_mtu_candidates_by_profile "$profile")

    for mtu in $base_candidates; do
        if [[ "$mtu" != "$selected_mtu" ]]; then
            result="$result $mtu"
        fi
    done

    echo "$result"
}

recommended_mtu_for_profile() {
    local profile="$1"
    case "$profile" in
        stable)
            echo "1232"
            ;;
        balanced)
            echo "1100"
            ;;
        lossy)
            echo "1024"
            ;;
        iran-optimized)
            echo "1008"
            ;;
        *)
            echo "1100"
            ;;
    esac
}

validate_subdomain() {
    local domain="$1"

    # Basic FQDN validation with labels 1-63 chars and total length <=253
    if [[ ${#domain} -gt 253 ]]; then
        return 1
    fi

    if [[ "$domain" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$ ]]; then
        return 0
    fi

    return 1
}

validate_tcp_port() {
    local value="$1"
    if ! [[ "$value" =~ ^[0-9]+$ ]]; then
        return 1
    fi
    if (( value < 1 || value > 65535 )); then
        return 1
    fi
    return 0
}

validate_uuid() {
    local value="$1"
    [[ "$value" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$ ]]
}

generate_vless_uuid() {
    local uuid=""
    if command -v python3 >/dev/null 2>&1; then
        uuid=$(python3 - <<'PY'
import uuid
print(uuid.uuid4())
PY
)
    elif command -v uuidgen >/dev/null 2>&1; then
        uuid=$(uuidgen 2>/dev/null || true)
    elif [[ -r /proc/sys/kernel/random/uuid ]]; then
        uuid=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || true)
    fi
    printf '%s' "$uuid"
}

ensure_xray_installed() {
    if command -v xray >/dev/null 2>&1; then
        return 0
    fi

    print_status "xray not found, installing..."

    detect_os
    case "$PKG_MANAGER" in
        apt)
            apt update || true
            apt install -y xray-core || apt install -y xray || true
            ;;
        dnf|yum)
            $PKG_MANAGER install -y xray-core || $PKG_MANAGER install -y xray || true
            ;;
    esac

    if command -v xray >/dev/null 2>&1; then
        return 0
    fi

    if ! command -v curl >/dev/null 2>&1; then
        print_error "curl is required to install xray automatically"
        return 1
    fi

    local installer="/tmp/oreyzon-xray-install.sh"
    if ! curl -fsSL "$XRAY_INSTALL_SCRIPT_URL" -o "$installer"; then
        print_error "failed to download xray installer"
        return 1
    fi
    chmod +x "$installer"
    if ! bash "$installer" install; then
        print_error "xray installer script failed"
        return 1
    fi

    command -v xray >/dev/null 2>&1
}

escape_config_value() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    printf '%s' "$value"
}

read_config_value() {
    local key="$1"
    local line

    line=$(grep -E "^${key}=\"" "$CONFIG_FILE" 2>/dev/null | tail -n1 || true)
    if [[ -z "$line" ]]; then
        printf '%s' ""
        return 0
    fi

    line="${line#*=}"
    line="${line#\"}"
    line="${line%\"}"
    line="${line//\\\"/\"}"
    line="${line//\\\\/\\}"
    printf '%s' "$line"
}

# Apply host-level network tuning for UDP-heavy workloads.
apply_network_tuning() {
    local profile="${1:-balanced}"
    local sysctl_file="/etc/sysctl.d/99-dnstt-tuning.conf"
    local rmem_max="33554432"
    local wmem_max="33554432"
    local backlog="5000"
    local udp_timeout="30"
    local udp_stream_timeout="120"
    local conntrack_max="262144"
    local somaxconn="4096"

    case "$profile" in
        stable)
            rmem_max="67108864"
            wmem_max="67108864"
            backlog="8192"
            udp_timeout="45"
            udp_stream_timeout="180"
            conntrack_max="393216"
            ;;
        balanced)
            ;;
        lossy)
            rmem_max="16777216"
            wmem_max="16777216"
            backlog="4096"
            udp_timeout="25"
            udp_stream_timeout="90"
            conntrack_max="196608"
            ;;
        iran-optimized)
            rmem_max="50331648"
            wmem_max="50331648"
            backlog="12000"
            udp_timeout="50"
            udp_stream_timeout="240"
            conntrack_max="524288"
            somaxconn="8192"
            ;;
    esac

    print_status "Applying kernel network tuning for dnstt profile: $profile"
    mkdir -p /etc/sysctl.d

    cat > "$sysctl_file" << 'EOF'
# dnstt network tuning
EOF

    cat >> "$sysctl_file" << EOF
net.core.rmem_max=${rmem_max}
net.core.wmem_max=${wmem_max}
net.core.rmem_default=1048576
net.core.wmem_default=1048576
net.core.netdev_max_backlog=${backlog}
net.core.somaxconn=${somaxconn}
net.ipv4.udp_rmem_min=16384
net.ipv4.udp_wmem_min=16384
net.netfilter.nf_conntrack_max=${conntrack_max}
net.netfilter.nf_conntrack_udp_timeout=${udp_timeout}
net.netfilter.nf_conntrack_udp_timeout_stream=${udp_stream_timeout}
EOF

    if grep -qw "bbr" /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        cat >> "$sysctl_file" << 'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
    fi

    if command -v sysctl &> /dev/null; then
        if sysctl --system >/dev/null 2>&1; then
            print_status "Kernel tuning loaded successfully"
        else
            print_warning "Failed to reload all sysctl configs; trying direct load"
            if sysctl -p "$sysctl_file" >/dev/null 2>&1; then
                print_status "Kernel tuning loaded from $sysctl_file"
            else
                print_warning "Could not apply sysctl tuning automatically"
            fi
        fi
    else
        print_warning "sysctl command not found; tuning file was created but not applied"
    fi
}

# Function to get user input
get_user_input() {
    # Load existing configuration if available
    local existing_domain=""
    local existing_mtu=""
    local existing_mode=""
    local existing_profile=""
    local existing_adaptive=""
    local existing_candidates=""
    local existing_vless_port=""
    local existing_vless_uuid=""
    local mtu_default="1100"
    local profile_changed="false"

    if load_existing_config; then
        existing_domain="$NS_SUBDOMAIN"
        existing_mtu="$MTU_VALUE"
        existing_mode="$TUNNEL_MODE"
        existing_profile="${NETWORK_PROFILE:-}"
        existing_adaptive="${ADAPTIVE_MTU:-}"
        existing_candidates="${MTU_CANDIDATES:-}"
        existing_vless_port="${VLESS_PORT:-21080}"
        existing_vless_uuid="${VLESS_UUID:-}"
        print_status "Found existing configuration for domain: $existing_domain"
    fi

    if [[ -z "$existing_profile" ]]; then
        existing_profile="balanced"
    fi

    if [[ -z "$existing_adaptive" ]]; then
        existing_adaptive="true"
    fi

    # Get nameserver subdomain
    while true; do
        if [[ -n "$existing_domain" ]]; then
            print_question "Enter the nameserver subdomain (current: $existing_domain): "
        else
            print_question "Enter the nameserver subdomain (e.g., t.example.com): "
        fi
        read -r NS_SUBDOMAIN

        # Use existing domain if user just presses enter
        if [[ -z "$NS_SUBDOMAIN" && -n "$existing_domain" ]]; then
            NS_SUBDOMAIN="$existing_domain"
        fi

        if [[ -n "$NS_SUBDOMAIN" ]] && validate_subdomain "$NS_SUBDOMAIN"; then
            local ns_label
            ns_label="${NS_SUBDOMAIN%%.*}"
            if (( ${#ns_label} > 4 )); then
                print_warning "For better DNS tunnel efficiency, use a short nameserver label (example: t.example.com)"
            fi
            break
        else
            print_error "Please enter a valid subdomain (e.g., t.example.com)"
        fi
    done

    # Get network profile
    while true; do
        echo "Select network profile:"
        echo "1) Stable link (higher throughput)"
        echo "2) Balanced (recommended)"
        echo "3) Lossy/restricted resolver (higher stability)"
        echo "4) Iran mobile/unstable ISP (advanced reliability tuning)"
        print_question "Enter choice (current: $existing_profile): "
        read -r NETWORK_PROFILE

        if [[ -z "$NETWORK_PROFILE" ]]; then
            NETWORK_PROFILE="$existing_profile"
            break
        fi

        case $NETWORK_PROFILE in
            1)
                NETWORK_PROFILE="stable"
                break
                ;;
            2)
                NETWORK_PROFILE="balanced"
                break
                ;;
            3)
                NETWORK_PROFILE="lossy"
                break
                ;;
            4)
                NETWORK_PROFILE="iran-optimized"
                break
                ;;
            stable|balanced|lossy|iran-optimized)
                break
                ;;
            *)
                print_error "Invalid choice. Please enter 1, 2, 3, or 4"
                ;;
        esac
    done

    if [[ "$NETWORK_PROFILE" != "$existing_profile" ]]; then
        profile_changed="true"
    fi

    case $NETWORK_PROFILE in
        stable)
            mtu_default="1232"
            ;;
        balanced)
            mtu_default="1100"
            ;;
        lossy)
            mtu_default="1024"
            ;;
        iran-optimized)
            mtu_default="1008"
            ;;
    esac

    # Adaptive MTU mode
    while true; do
        echo "Adaptive MTU mode:"
        echo "1) Enabled (auto fallback for unstable resolver paths)"
        echo "2) Disabled (fixed MTU only)"
        print_question "Enter choice (current: $existing_adaptive): "
        read -r ADAPTIVE_MTU

        if [[ -z "$ADAPTIVE_MTU" ]]; then
            ADAPTIVE_MTU="$existing_adaptive"
            break
        fi

        case $ADAPTIVE_MTU in
            1|true|enabled|on)
                ADAPTIVE_MTU="true"
                break
                ;;
            2|false|disabled|off)
                ADAPTIVE_MTU="false"
                break
                ;;
            *)
                print_error "Invalid choice. Please enter 1 or 2"
                ;;
        esac
    done

    # Get MTU value with validation for DNS tunnel safety range
    while true; do
        if [[ -n "$existing_mtu" ]]; then
            print_question "Enter MTU value (current: $existing_mtu, recommended for $NETWORK_PROFILE: $mtu_default): "
        else
            print_question "Enter MTU value (recommended for $NETWORK_PROFILE: $mtu_default): "
        fi
        read -r MTU_VALUE

        if [[ -z "$MTU_VALUE" ]]; then
            if [[ -n "$existing_mtu" ]]; then
                MTU_VALUE="$existing_mtu"
            else
                MTU_VALUE="$mtu_default"
            fi
        fi

        if validate_mtu "$MTU_VALUE"; then
            break
        fi

        print_error "Invalid MTU. Use a number between 512 and 1232."
    done

    if [[ "$ADAPTIVE_MTU" == "true" ]]; then
        if [[ -n "$existing_candidates" && "$profile_changed" != "true" ]]; then
            MTU_CANDIDATES="$existing_candidates"
        else
            MTU_CANDIDATES=$(build_mtu_candidates "$MTU_VALUE" "$NETWORK_PROFILE")
        fi
    else
        MTU_CANDIDATES="$MTU_VALUE"
    fi

    # Get tunnel mode
    while true; do
        echo "Select tunnel mode:"
        echo "1) SOCKS proxy"
        echo "2) SSH mode"
        echo "3) VLESS (Xray)"
        if [[ -n "$existing_mode" ]]; then
            local mode_number
            if [[ "$existing_mode" == "socks" ]]; then
                mode_number="1"
            elif [[ "$existing_mode" == "ssh" ]]; then
                mode_number="2"
            else
                mode_number="3"
            fi
            print_question "Enter choice (current: $mode_number - $existing_mode): "
        else
            print_question "Enter choice (1, 2, or 3): "
        fi
        read -r TUNNEL_MODE

        # Use existing mode if user just presses enter
        if [[ -z "$TUNNEL_MODE" && -n "$existing_mode" ]]; then
            TUNNEL_MODE="$existing_mode"
            break
        fi

        case $TUNNEL_MODE in
            1)
                TUNNEL_MODE="socks"
                break
                ;;
            2)
                TUNNEL_MODE="ssh"
                break
                ;;
            3)
                TUNNEL_MODE="vless"
                break
                ;;
            *)
                print_error "Invalid choice. Please enter 1, 2, or 3"
                ;;
        esac
    done

    if [[ "$TUNNEL_MODE" == "vless" ]]; then
        while true; do
            if [[ -n "$existing_vless_port" ]]; then
                print_question "Enter VLESS inbound port (current: ${existing_vless_port}): "
            else
                print_question "Enter VLESS inbound port (default: 21080): "
            fi
            read -r VLESS_PORT
            if [[ -z "$VLESS_PORT" && -n "$existing_vless_port" ]]; then
                VLESS_PORT="$existing_vless_port"
            elif [[ -z "$VLESS_PORT" ]]; then
                VLESS_PORT="21080"
            fi
            if validate_tcp_port "$VLESS_PORT"; then
                break
            fi
            print_error "Invalid port. Enter a number between 1 and 65535."
        done

        while true; do
            if [[ -n "$existing_vless_uuid" ]]; then
                print_question "Enter VLESS UUID (Enter to keep current): "
            else
                print_question "Enter VLESS UUID (Enter for auto): "
            fi
            read -r VLESS_UUID
            if [[ -z "$VLESS_UUID" && -n "$existing_vless_uuid" ]]; then
                VLESS_UUID="$existing_vless_uuid"
            fi
            if [[ -z "$VLESS_UUID" ]]; then
                VLESS_UUID=$(generate_vless_uuid)
            fi
            if validate_uuid "$VLESS_UUID"; then
                break
            fi
            print_error "Invalid UUID format."
        done
    fi

    print_status "Configuration:"
    print_status "  Nameserver subdomain: $NS_SUBDOMAIN"
    print_status "  Network profile: $NETWORK_PROFILE"
    print_status "  MTU: $MTU_VALUE"
    print_status "  Adaptive MTU: $ADAPTIVE_MTU"
    print_status "  MTU candidates: $MTU_CANDIDATES"
    print_status "  Tunnel mode: $TUNNEL_MODE"
    if [[ "$TUNNEL_MODE" == "vless" ]]; then
        print_status "  VLESS port: $VLESS_PORT"
        print_status "  VLESS UUID: $VLESS_UUID"
    fi
}

# Function to download and verify dnstt-server
download_dnstt_server() {
    local filename="dnstt-server-linux-${ARCH}"
    local filepath="${INSTALL_DIR}/dnstt-server"

    # Check if file already exists
    if [ -f "$filepath" ]; then
        print_status "dnstt-server already exists at $filepath"
        return 0
    fi

    print_status "Downloading dnstt-server..."

    # Download the binary
    if ! curl -fLso "/tmp/$filename" "${DNSTT_BASE_URL}/$filename"; then
        print_error "Failed to download ${DNSTT_BASE_URL}/$filename"
        exit 1
    fi

    # Download checksums
    if ! curl -fLso "/tmp/MD5SUMS" "${DNSTT_BASE_URL}/MD5SUMS"; then
        print_error "Failed to download MD5SUMS"
        exit 1
    fi
    if ! curl -fLso "/tmp/SHA1SUMS" "${DNSTT_BASE_URL}/SHA1SUMS"; then
        print_error "Failed to download SHA1SUMS"
        exit 1
    fi
    if ! curl -fLso "/tmp/SHA256SUMS" "${DNSTT_BASE_URL}/SHA256SUMS"; then
        print_error "Failed to download SHA256SUMS"
        exit 1
    fi

    # Verify checksums
    print_status "Verifying file integrity..."

    local old_pwd
    old_pwd=$(pwd)
    cd /tmp

    # Verify MD5
    if md5sum -c <(grep "$filename" MD5SUMS) 2>/dev/null; then
        print_status "MD5 checksum verified"
    else
        print_error "MD5 checksum verification failed"
        exit 1
    fi

    # Verify SHA1
    if sha1sum -c <(grep "$filename" SHA1SUMS) 2>/dev/null; then
        print_status "SHA1 checksum verified"
    else
        print_error "SHA1 checksum verification failed"
        exit 1
    fi

    # Verify SHA256
    if sha256sum -c <(grep "$filename" SHA256SUMS) 2>/dev/null; then
        print_status "SHA256 checksum verified"
    else
        print_error "SHA256 checksum verification failed"
        exit 1
    fi

    # Move to install directory and make executable
    chmod +x "/tmp/$filename"
    mv "/tmp/$filename" "$filepath"
    cd "$old_pwd"

    print_status "dnstt-server installed successfully"
}

# Function to create dnstt user
create_dnstt_user() {
    print_status "Creating dnstt user..."

    if ! id "$DNSTT_USER" &>/dev/null; then
        useradd -r -s /bin/false -d /nonexistent -c "dnstt service user" "$DNSTT_USER"
        print_status "Created user: $DNSTT_USER"
    else
        print_status "User $DNSTT_USER already exists"
    fi

    # Create config directory first
    mkdir -p "$CONFIG_DIR"
    mkdir -p "$STATE_DIR"

    # Keep directory root-owned and allow service group access only
    chown root:"$DNSTT_USER" "$CONFIG_DIR"
    chmod 750 "$CONFIG_DIR"
    chown root:"$DNSTT_USER" "$STATE_DIR"
    chmod 750 "$STATE_DIR"
}

# Function to generate keys
generate_keys() {
    # Generate key file names based on subdomain
    local key_prefix
    # shellcheck disable=SC2001
    key_prefix=$(echo "$NS_SUBDOMAIN" | sed 's/\./_/g')
    PRIVATE_KEY_FILE="${CONFIG_DIR}/${key_prefix}_server.key"
    PUBLIC_KEY_FILE="${CONFIG_DIR}/${key_prefix}_server.pub"

    # Check if keys already exist for this domain
    if [[ -f "$PRIVATE_KEY_FILE" && -f "$PUBLIC_KEY_FILE" ]]; then
        print_status "Found existing keys for domain: $NS_SUBDOMAIN"
        print_status "  Private key: $PRIVATE_KEY_FILE"
        print_status "  Public key: $PUBLIC_KEY_FILE"

        # Verify key ownership and permissions
        chown "$DNSTT_USER":"$DNSTT_USER" "$PRIVATE_KEY_FILE" "$PUBLIC_KEY_FILE"
        chmod 600 "$PRIVATE_KEY_FILE"
        chmod 644 "$PUBLIC_KEY_FILE"

        print_status "Using existing keys (verified ownership and permissions)"
    else
        print_status "Generating new keys for domain: $NS_SUBDOMAIN"

        # Generate keys (run as root, then change ownership)
        dnstt-server -gen-key -privkey-file "$PRIVATE_KEY_FILE" -pubkey-file "$PUBLIC_KEY_FILE"

        # Set proper ownership and permissions
        chown "$DNSTT_USER":"$DNSTT_USER" "$PRIVATE_KEY_FILE" "$PUBLIC_KEY_FILE"
        chmod 600 "$PRIVATE_KEY_FILE"
        chmod 644 "$PUBLIC_KEY_FILE"

        print_status "New keys generated:"
        print_status "  Private key: $PRIVATE_KEY_FILE"
        print_status "  Public key: $PUBLIC_KEY_FILE"
    fi

    # Always display public key content
    print_status "Public key content:"
    cat "$PUBLIC_KEY_FILE"
}

# Function to configure iptables rules
configure_iptables() {
    print_status "Configuring iptables rules for DNS redirection..."

    # Verify iptables is available
    if ! command -v iptables &> /dev/null; then
        print_error "iptables command not found. Cannot configure firewall rules."
        exit 1
    fi

    # Get the primary network interface
    local interface
    interface=$(ip route | grep default | awk '{print $5}' | head -1)
    if [[ -z "$interface" ]]; then
        # Try alternative method to get interface
        interface=$(ip link show | grep -E "^[0-9]+: (eth|ens|enp)" | head -1 | cut -d':' -f2 | awk '{print $1}')
        if [[ -z "$interface" ]]; then
            interface="eth0"  # fallback
            print_warning "Could not detect network interface, using eth0 as fallback"
        else
            print_status "Detected network interface: $interface"
        fi
    else
        print_status "Using network interface: $interface"
    fi

    # IPv4 rules
    print_status "Setting up IPv4 iptables rules..."

    if iptables -C INPUT -p udp --dport "$DNSTT_PORT" -j ACCEPT 2>/dev/null; then
        print_status "IPv4 INPUT rule already exists"
    else
        if ! iptables -I INPUT -p udp --dport "$DNSTT_PORT" -j ACCEPT; then
            print_error "Failed to add IPv4 INPUT rule"
            exit 1
        fi
    fi

    if iptables -t nat -C PREROUTING -i "$interface" -p udp --dport 53 -j REDIRECT --to-ports "$DNSTT_PORT" 2>/dev/null; then
        print_status "IPv4 NAT rule already exists"
    else
        if ! iptables -t nat -I PREROUTING -i "$interface" -p udp --dport 53 -j REDIRECT --to-ports "$DNSTT_PORT"; then
            print_error "Failed to add IPv4 NAT rule"
            exit 1
        fi
    fi

    print_status "IPv4 iptables rules configured successfully"

    # IPv6 rules (if IPv6 and ip6tables are available)
    if command -v ip6tables &> /dev/null && [ -f /proc/net/if_inet6 ]; then
        print_status "Setting up IPv6 iptables rules..."

        if ip6tables -C INPUT -p udp --dport "$DNSTT_PORT" -j ACCEPT 2>/dev/null; then
            print_status "IPv6 INPUT rule already exists"
        else
            if ip6tables -I INPUT -p udp --dport "$DNSTT_PORT" -j ACCEPT 2>/dev/null; then
                print_status "IPv6 INPUT rule added successfully"
            else
                print_warning "Failed to add IPv6 INPUT rule (IPv6 might not be fully configured)"
            fi
        fi

        if ip6tables -t nat -C PREROUTING -i "$interface" -p udp --dport 53 -j REDIRECT --to-ports "$DNSTT_PORT" 2>/dev/null; then
            print_status "IPv6 NAT rule already exists"
        else
            if ip6tables -t nat -I PREROUTING -i "$interface" -p udp --dport 53 -j REDIRECT --to-ports "$DNSTT_PORT" 2>/dev/null; then
                print_status "IPv6 NAT rule added successfully"
            else
                print_warning "Failed to add IPv6 NAT rule (IPv6 NAT might not be supported)"
            fi
        fi
    else
        if ! command -v ip6tables &> /dev/null; then
            print_warning "ip6tables not available, skipping IPv6 rules"
        elif [ ! -f /proc/net/if_inet6 ]; then
            print_warning "IPv6 not enabled on system, skipping IPv6 rules"
        fi
    fi

    # Save iptables rules based on distribution
    save_iptables_rules
}

# Function to save iptables rules with better error handling
save_iptables_rules() {
    print_status "Saving iptables rules..."

    case $PKG_MANAGER in
        dnf|yum)
            # For RHEL-based systems
            if command -v iptables-save &> /dev/null; then
                # Create directory if it doesn't exist
                mkdir -p /etc/sysconfig

                if iptables-save > /etc/sysconfig/iptables; then
                    print_status "IPv4 iptables rules saved to /etc/sysconfig/iptables"
                else
                    print_warning "Failed to save IPv4 iptables rules"
                fi

                if command -v ip6tables-save &> /dev/null && [ -f /proc/net/if_inet6 ]; then
                    if ip6tables-save > /etc/sysconfig/ip6tables; then
                        print_status "IPv6 iptables rules saved to /etc/sysconfig/ip6tables"
                    else
                        print_warning "Failed to save IPv6 iptables rules"
                    fi
                fi

                # Enable and start iptables service if available
                if systemctl list-unit-files | grep -q iptables.service; then
                    systemctl enable iptables 2>/dev/null || print_warning "Could not enable iptables service"
                    if command -v ip6tables &> /dev/null && [ -f /proc/net/if_inet6 ]; then
                        systemctl enable ip6tables 2>/dev/null || print_warning "Could not enable ip6tables service"
                    fi
                fi
            else
                print_warning "iptables-save not available, rules will not persist after reboot"
            fi
            ;;
        apt)
            # For Debian-based systems
            if command -v iptables-save &> /dev/null; then
                # Create directory if it doesn't exist
                mkdir -p /etc/iptables

                if iptables-save > /etc/iptables/rules.v4; then
                    print_status "IPv4 iptables rules saved to /etc/iptables/rules.v4"
                else
                    print_warning "Failed to save IPv4 iptables rules"
                fi

                if command -v ip6tables-save &> /dev/null && [ -f /proc/net/if_inet6 ]; then
                    if ip6tables-save > /etc/iptables/rules.v6; then
                        print_status "IPv6 iptables rules saved to /etc/iptables/rules.v6"
                    else
                        print_warning "Failed to save IPv6 iptables rules"
                    fi
                fi

                # Try to enable netfilter-persistent if available
                if systemctl list-unit-files | grep -q netfilter-persistent.service; then
                    systemctl enable netfilter-persistent 2>/dev/null || print_warning "Could not enable netfilter-persistent service"
                fi
            else
                print_warning "iptables-save not available, rules will not persist after reboot"
            fi
            ;;
    esac
}

# Function to configure firewall
configure_firewall() {
    print_status "Configuring firewall..."

    # Check if firewalld is available and active
    if command -v firewall-cmd &> /dev/null && systemctl is-active --quiet firewalld; then
        print_status "Configuring active firewalld..."
        firewall-cmd --permanent --add-port="$DNSTT_PORT"/udp
        firewall-cmd --permanent --add-port=53/udp
        firewall-cmd --reload
        print_status "Firewalld configured successfully"

    # Check if ufw is available and active
    elif command -v ufw &> /dev/null && ufw status | grep -q "Status: active"; then
        print_status "Configuring active ufw..."
        ufw allow "$DNSTT_PORT"/udp
        ufw allow 53/udp
        print_status "UFW configured successfully"

    else
        print_status "No active firewall service detected"
        print_status "Available firewall tools:"

        # List available but inactive firewall tools
        if command -v firewall-cmd &> /dev/null; then
            print_status "  - firewalld (inactive)"
        fi
        if command -v ufw &> /dev/null; then
            print_status "  - ufw (inactive)"
        fi

        print_status "Relying on iptables rules only"
        print_status "If you have a firewall active, manually allow ports $DNSTT_PORT/udp and 53/udp"
    fi

    # Configure iptables rules regardless of firewall service
    configure_iptables
}

# Function to detect SSH port
detect_ssh_port() {
    local ssh_port

    if command -v sshd >/dev/null 2>&1; then
        ssh_port=$(sshd -T 2>/dev/null | awk '/^port / {print $2; exit}')
    fi

    if [[ -z "$ssh_port" ]] && [ -f /etc/ssh/sshd_config ]; then
        ssh_port=$(awk '
            tolower($1) == "port" && $2 ~ /^[0-9]+$/ {
                print $2
                exit
            }
        ' /etc/ssh/sshd_config 2>/dev/null || true)
    fi

    if [[ -z "$ssh_port" ]]; then
        ssh_port=$(ss -tln 2>/dev/null | awk '
            /LISTEN/ && /:22[[:space:]]*$/ {print "22"; exit}
            /LISTEN/ && /sshd/ {
                split($4, a, ":")
                print a[length(a)]
                exit
            }
        ')
    fi

    if [[ -z "$ssh_port" ]]; then
        # Fallback to default SSH port
        ssh_port="22"
    fi
    echo "$ssh_port"
}

stop_vless_service() {
    if ! command -v systemctl >/dev/null 2>&1; then
        return 0
    fi
    if systemctl list-unit-files | grep -q "^${XRAY_SERVICE_NAME}\.service"; then
        systemctl stop "${XRAY_SERVICE_NAME}" 2>/dev/null || true
        systemctl disable "${XRAY_SERVICE_NAME}" 2>/dev/null || true
    fi
}

setup_vless() {
    print_status "Setting up VLESS (Xray)..."
    VLESS_LAST_ERROR_CODE=""

    if ! validate_tcp_port "${VLESS_PORT:-}"; then
        print_error "Invalid VLESS port: ${VLESS_PORT}"
        VLESS_LAST_ERROR_CODE="INVALID_VLESS_PORT"
        return 1
    fi

    if [[ -z "${VLESS_UUID:-}" ]]; then
        VLESS_UUID=$(generate_vless_uuid)
    fi
    if ! validate_uuid "${VLESS_UUID:-}"; then
        print_error "Invalid VLESS UUID: ${VLESS_UUID}"
        VLESS_LAST_ERROR_CODE="INVALID_VLESS_UUID"
        return 1
    fi

    if ! ensure_xray_installed; then
        print_error "Failed to install xray"
        VLESS_LAST_ERROR_CODE="XRAY_INSTALL_FAILED"
        return 1
    fi

    local xray_bin
    xray_bin=$(command -v xray || true)
    if [[ -z "$xray_bin" ]]; then
        print_error "xray binary not found after installation"
        VLESS_LAST_ERROR_CODE="XRAY_INSTALL_FAILED"
        return 1
    fi

    if ! mkdir -p "$VLESS_CONFIG_DIR"; then
        VLESS_LAST_ERROR_CODE="VLESS_CONFIG_FAILED"
        return 1
    fi
    if ! cat > "$VLESS_CONFIG_FILE" << EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "tag": "oreyzon-vless-in",
      "listen": "127.0.0.1",
      "port": ${VLESS_PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${VLESS_UUID}"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp"
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    }
  ]
}
EOF
    then
        VLESS_LAST_ERROR_CODE="VLESS_CONFIG_FAILED"
        return 1
    fi
    if ! chown root:"$DNSTT_USER" "$VLESS_CONFIG_FILE"; then
        VLESS_LAST_ERROR_CODE="VLESS_CONFIG_FAILED"
        return 1
    fi
    if ! chmod 640 "$VLESS_CONFIG_FILE"; then
        VLESS_LAST_ERROR_CODE="VLESS_CONFIG_FAILED"
        return 1
    fi
    if ! chmod 750 "$VLESS_CONFIG_DIR"; then
        VLESS_LAST_ERROR_CODE="VLESS_CONFIG_FAILED"
        return 1
    fi

    local service_file="${SYSTEMD_DIR}/${XRAY_SERVICE_NAME}.service"
    if ! cat > "$service_file" << EOF
[Unit]
Description=Oreyzon Xray VLESS Inbound
After=network.target
Wants=network.target

[Service]
Type=simple
User=$DNSTT_USER
Group=$DNSTT_USER
ExecStart=${xray_bin} run -config ${VLESS_CONFIG_FILE}
Restart=always
RestartSec=2
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadOnlyPaths=/
ReadWritePaths=${VLESS_CONFIG_DIR}

[Install]
WantedBy=multi-user.target
EOF
    then
        VLESS_LAST_ERROR_CODE="XRAY_SERVICE_FAILED"
        return 1
    fi

    if ! systemctl daemon-reload; then
        VLESS_LAST_ERROR_CODE="XRAY_SERVICE_FAILED"
        return 1
    fi
    if ! systemctl enable --now "${XRAY_SERVICE_NAME}"; then
        print_error "Failed to start ${XRAY_SERVICE_NAME}"
        VLESS_LAST_ERROR_CODE="XRAY_SERVICE_FAILED"
        return 1
    fi
    if ! systemctl is-active --quiet "${XRAY_SERVICE_NAME}"; then
        print_error "${XRAY_SERVICE_NAME} is not active"
        VLESS_LAST_ERROR_CODE="XRAY_SERVICE_FAILED"
        return 1
    fi

    print_status "VLESS inbound ready on 127.0.0.1:${VLESS_PORT}"
}

# Function to install and configure Dante SOCKS proxy
setup_dante() {
    print_status "Setting up Dante SOCKS proxy..."

    # Install Dante
    case $PKG_MANAGER in
        dnf|yum)
            $PKG_MANAGER install -y dante-server
            ;;
        apt)
            apt install -y dante-server
            ;;
    esac

    # Get the primary network interface for external interface
    local external_interface
    external_interface=$(ip route | grep default | awk '{print $5}' | head -1)
    if [[ -z "$external_interface" ]]; then
        external_interface="eth0"  # fallback
    fi

    # Configure Dante
    cat > /etc/danted.conf << EOF
# Dante SOCKS server configuration
logoutput: syslog
user.privileged: root
user.unprivileged: nobody

# Internal interface (where clients connect)
internal: 127.0.0.1 port = 1080

# External interface (where connections go out)
external: $external_interface

# Authentication method
socksmethod: none

# Compatibility settings
compatibility: sameport
extension: bind

# Client rules - allow connections from localhost
client pass {
    from: 127.0.0.0/8 to: 0.0.0.0/0
    log: error
}

# SOCKS rules - allow SOCKS requests to anywhere
socks pass {
    from: 127.0.0.0/8 to: 0.0.0.0/0
    command: bind connect udpassociate
    log: error
}

# Block IPv6 if not properly configured
socks block {
    from: 0.0.0.0/0 to: ::/0
    log: error
}

client block {
    from: 0.0.0.0/0 to: ::/0
    log: error
}
EOF

    # Enable and start Dante service
    systemctl enable danted
    systemctl restart danted

    print_status "Dante SOCKS proxy configured and started on port 1080"
    print_status "External interface: $external_interface"
}

write_runtime_env() {
    local target_port="$1"

    cat > "$RUNTIME_ENV_FILE" << EOF
DNSTT_UDP_PORT=${DNSTT_PORT}
DNSTT_PRIVKEY_FILE=${PRIVATE_KEY_FILE}
DNSTT_MTU=${MTU_VALUE}
DNSTT_DOMAIN=${NS_SUBDOMAIN}
DNSTT_TARGET_PORT=${target_port}
EOF

    chmod 640 "$RUNTIME_ENV_FILE"
    chown root:"$DNSTT_USER" "$RUNTIME_ENV_FILE"
}

# Function to create systemd service
create_systemd_service() {
    print_status "Creating systemd service..."

    local service_name="dnstt-server"
    local service_file="${SYSTEMD_DIR}/${service_name}.service"
    local target_port

    case "$TUNNEL_MODE" in
        ssh)
            target_port=$(detect_ssh_port)
            print_status "Detected SSH port: $target_port"
            ;;
        vless)
            target_port="${VLESS_PORT:-21080}"
            print_status "Using VLESS target port: $target_port"
            ;;
        *)
            target_port="1080"  # Dante SOCKS port
            ;;
    esac

    write_runtime_env "$target_port"

    # Stop service if it's running to allow reconfiguration
    if systemctl is-active --quiet "$service_name"; then
        print_status "Stopping existing dnstt-server service for reconfiguration..."
        systemctl stop "$service_name"
    fi

    # Create systemd service file
    cat > "$service_file" << EOF
[Unit]
Description=dnstt DNS Tunnel Server
After=network.target
Wants=network.target
StartLimitIntervalSec=60
StartLimitBurst=12

[Service]
Type=simple
User=$DNSTT_USER
Group=$DNSTT_USER
EnvironmentFile=-${RUNTIME_ENV_FILE}
ExecStart=${INSTALL_DIR}/dnstt-server -udp :\$DNSTT_UDP_PORT -privkey-file \$DNSTT_PRIVKEY_FILE -mtu \$DNSTT_MTU \$DNSTT_DOMAIN 127.0.0.1:\$DNSTT_TARGET_PORT
Restart=always
RestartSec=2
KillMode=mixed
TimeoutStopSec=5
LimitNOFILE=1048576
TasksMax=8192
CPUWeight=85
IOWeight=85

# Security settings
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateDevices=true
ReadOnlyPaths=/
ReadWritePaths=${CONFIG_DIR}
PrivateTmp=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX

[Install]
WantedBy=multi-user.target
EOF

    # Reload systemd and enable service
    systemctl daemon-reload
    systemctl enable "$service_name"

    print_status "Systemd service created: $service_name"
    print_status "Service will run as user: $DNSTT_USER"
    print_status "Service will listen on port: $DNSTT_PORT (redirected from port 53)"
    print_status "Service will tunnel to 127.0.0.1:$target_port"
    print_status "Mode: $TUNNEL_MODE"
}

create_health_monitor() {
    local health_script="${INSTALL_DIR}/dnstt-healthcheck"
    local health_service="${SYSTEMD_DIR}/dnstt-healthcheck.service"
    local health_timer="${SYSTEMD_DIR}/dnstt-healthcheck.timer"

    print_status "Creating dnstt health monitor..."

    mkdir -p "$STATE_DIR"

    cat > "$health_script" << EOF
#!/bin/bash
set -e
set -o pipefail

SERVICE_NAME="dnstt-server"
LISTEN_PORT="${DNSTT_PORT}"
CONFIG_FILE="${CONFIG_FILE}"
RUNTIME_ENV_FILE="${RUNTIME_ENV_FILE}"
STATE_FILE="${STATE_DIR}/adaptive-mtu.state"
COOLDOWN_SEC=180
UPGRADE_SEC=1800

read_cfg() {
    local key="\$1"
    local line
    line=\$(grep -E "^\${key}=\\\"" "\$CONFIG_FILE" 2>/dev/null | tail -n1 || true)
    if [[ -z "\$line" ]]; then
        echo ""
        return 0
    fi
    line="\${line#*=}"
    line="\${line#\\\"}"
    line="\${line%\\\"}"
    line="\${line//\\\\\\\"/\\\"}"
    line="\${line//\\\\\\\\/\\\\}"
    echo "\$line"
}

read_env_value() {
    local key="\$1"
    local line
    line=\$(grep -E "^\${key}=" "\$RUNTIME_ENV_FILE" 2>/dev/null | tail -n1 || true)
    if [[ -z "\$line" ]]; then
        echo ""
        return 0
    fi
    echo "\${line#*=}"
}

write_runtime_mtu() {
    local new_mtu="\$1"

    if grep -q '^DNSTT_MTU=' "\$RUNTIME_ENV_FILE" 2>/dev/null; then
        sed -i -E "s/^DNSTT_MTU=.*/DNSTT_MTU=\${new_mtu}/" "\$RUNTIME_ENV_FILE"
    else
        echo "DNSTT_MTU=\${new_mtu}" >> "\$RUNTIME_ENV_FILE"
    fi

    if grep -q '^MTU_VALUE=' "\$CONFIG_FILE" 2>/dev/null; then
        sed -i -E "s/^MTU_VALUE=\\\"[0-9]+\\\"/MTU_VALUE=\\\"\${new_mtu}\\\"/" "\$CONFIG_FILE"
    fi
}

now=\$(date +%s)
last_switch=0
if [ -f "\$STATE_FILE" ]; then
    # shellcheck source=/dev/null
    . "\$STATE_FILE" || true
fi

adaptive=\$(read_cfg "ADAPTIVE_MTU")
if [[ -z "\$adaptive" ]]; then
    adaptive="true"
fi

candidates=\$(read_cfg "MTU_CANDIDATES")
if [[ -z "\$candidates" ]]; then
    candidates="\$(read_cfg "MTU_VALUE")"
fi

current_mtu=\$(read_env_value "DNSTT_MTU")
if [[ -z "\$current_mtu" ]]; then
    current_mtu=\$(read_cfg "MTU_VALUE")
fi
if [[ -z "\$current_mtu" ]]; then
    current_mtu="${MTU_VALUE}"
fi

if ! systemctl is-active --quiet "\$SERVICE_NAME"; then
    logger -t dnstt-healthcheck "dnstt-server inactive, restarting service"
    systemctl restart "\$SERVICE_NAME"
    exit 0
fi

if ! ss -lun | awk -v port="\$LISTEN_PORT" '\$5 ~ ":" port "\$" {found=1} END {exit(found ? 0 : 1)}'; then
    logger -t dnstt-healthcheck "dnstt-server is active but UDP port \$LISTEN_PORT is not listening, restarting service"
    systemctl restart "\$SERVICE_NAME"
    exit 0
fi

if [[ "\$adaptive" != "true" ]]; then
    exit 0
fi

mapfile -t mtu_list < <(for x in \$candidates; do echo "\$x"; done)
current_index=-1
for i in "\${!mtu_list[@]}"; do
    if [[ "\${mtu_list[\$i]}" == "\$current_mtu" ]]; then
        current_index="\$i"
        break
    fi
done

if (( current_index < 0 )); then
    current_index=0
fi

recent_logs=\$(journalctl -u "\$SERVICE_NAME" --since "4 min ago" --no-pager 2>/dev/null || true)
error_pattern='(mtu|too large|packet too big|fragment|truncat|servfail|i/o timeout|deadline exceeded|short write|overflow)'

if echo "\$recent_logs" | grep -Eqi "\$error_pattern"; then
    if (( now - last_switch < COOLDOWN_SEC )); then
        exit 0
    fi

    next_index=\$((current_index + 1))
    if (( next_index < \${#mtu_list[@]} )); then
        next_mtu="\${mtu_list[\$next_index]}"
        if [[ "\$next_mtu" =~ ^[0-9]+$ ]]; then
            write_runtime_mtu "\$next_mtu"
            echo "last_switch=\$now" > "\$STATE_FILE"
            logger -t dnstt-healthcheck "Adaptive MTU fallback: \$current_mtu -> \$next_mtu"
            systemctl restart "\$SERVICE_NAME"
            exit 0
        fi
    fi
fi

# Conservative step-up after long stability period.
if (( current_index > 0 )) && (( now - last_switch > UPGRADE_SEC )); then
    prev_index=\$((current_index - 1))
    prev_mtu="\${mtu_list[\$prev_index]}"
    if [[ "\$prev_mtu" =~ ^[0-9]+$ ]]; then
        write_runtime_mtu "\$prev_mtu"
        echo "last_switch=\$now" > "\$STATE_FILE"
        logger -t dnstt-healthcheck "Adaptive MTU step-up: \$current_mtu -> \$prev_mtu"
        systemctl restart "\$SERVICE_NAME"
    fi
fi
EOF
    chmod +x "$health_script"
    chown root:root "$health_script"

    cat > "$health_service" << EOF
[Unit]
Description=dnstt Health Check

[Service]
Type=oneshot
ExecStart=${health_script}
EOF

    cat > "$health_timer" << EOF
[Unit]
Description=Run dnstt health check every 90 seconds

[Timer]
OnBootSec=2min
OnUnitActiveSec=90s
RandomizedDelaySec=20s
Unit=dnstt-healthcheck.service

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload
    systemctl enable --now dnstt-healthcheck.timer
    print_status "dnstt health monitor timer enabled"
}

# Function to start services
start_services() {
    print_status "Starting services..."

    # Start dnstt-server service
    systemctl start dnstt-server

    print_status "dnstt-server service started"

    # Show service status
    systemctl status dnstt-server --no-pager -l

    if systemctl is-active --quiet dnstt-healthcheck.timer; then
        print_status "Adaptive monitor timer is active"
    fi
}

# Function to display final information
display_final_info() {
    print_success_box
}

json_escape() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//$'\n'/ }"
    value="${value//$'\r'/ }"
    printf '%s' "$value"
}

api_response() {
    local ok="$1"
    local code="$2"
    local message="$3"
    local data_json="${4-}"
    if [[ -z "$data_json" ]]; then
        data_json='{}'
    fi
    API_RESPONDED=true
    local message_escaped
    message_escaped=$(json_escape "$message")
    printf '{"ok":%s,"code":"%s","message":"%s","data":%s}\n' "$ok" "$code" "$message_escaped" "$data_json"
}

api_ok() {
    api_response "true" "$1" "$2" "${3-}"
}

api_fail() {
    api_response "false" "$1" "$2" "${3-}"
}

read_runtime_value() {
    local key="$1"
    local line
    line=$(grep -E "^${key}=" "$RUNTIME_ENV_FILE" 2>/dev/null | tail -n1 || true)
    if [[ -z "$line" ]]; then
        printf '%s' ""
    else
        printf '%s' "${line#*=}"
    fi
}

api_setup_state_data() {
    local cfg_exists="false"
    local runtime_exists="false"
    local service_exists="false"
    local ns_subdomain=""
    local network_profile=""
    local tunnel_mode=""
    local mtu=""
    local adaptive="true"
    local vless_port=""
    local vless_uuid=""
    local is_configured="false"

    if [[ -f "$CONFIG_FILE" ]]; then
        cfg_exists="true"
        ns_subdomain=$(read_config_value "NS_SUBDOMAIN")
        network_profile=$(read_config_value "NETWORK_PROFILE")
        tunnel_mode=$(read_config_value "TUNNEL_MODE")
        mtu=$(read_config_value "MTU_VALUE")
        adaptive=$(read_config_value "ADAPTIVE_MTU")
        vless_port=$(read_config_value "VLESS_PORT")
        vless_uuid=$(read_config_value "VLESS_UUID")
    fi

    if [[ -f "$RUNTIME_ENV_FILE" ]]; then
        runtime_exists="true"
    fi

    if [[ -f "${SYSTEMD_DIR}/dnstt-server.service" ]]; then
        service_exists="true"
    fi

    if [[ -n "$ns_subdomain" && "$runtime_exists" = "true" && "$service_exists" = "true" ]]; then
        is_configured="true"
    fi

    local service_active="unknown"
    local service_enabled="unknown"
    if command -v systemctl >/dev/null 2>&1; then
        service_active=$(systemctl is-active dnstt-server 2>/dev/null || true)
        service_enabled=$(systemctl is-enabled dnstt-server 2>/dev/null || true)
        [[ -z "$service_active" ]] && service_active="unknown"
        [[ -z "$service_enabled" ]] && service_enabled="unknown"
    fi

    local ns_e
    local profile_e
    local tunnel_e
    local mtu_e
    local adaptive_e
    local vless_port_e
    local vless_uuid_e
    ns_e=$(json_escape "$ns_subdomain")
    profile_e=$(json_escape "$network_profile")
    tunnel_e=$(json_escape "$tunnel_mode")
    mtu_e=$(json_escape "$mtu")
    adaptive_e=$(json_escape "$adaptive")
    vless_port_e=$(json_escape "$vless_port")
    vless_uuid_e=$(json_escape "$vless_uuid")

    printf '{"is_configured":%s,"config_exists":%s,"runtime_exists":%s,"service_exists":%s,"service":{"active":"%s","enabled":"%s"},"config":{"ns_subdomain":"%s","network_profile":"%s","tunnel_mode":"%s","mtu":"%s","adaptive_mtu":"%s","vless_port":"%s","vless_uuid":"%s"}}' \
        "$is_configured" "$cfg_exists" "$runtime_exists" "$service_exists" \
        "$(json_escape "$service_active")" "$(json_escape "$service_enabled")" \
        "$ns_e" "$profile_e" "$tunnel_e" "$mtu_e" "$adaptive_e" "$vless_port_e" "$vless_uuid_e"
}

api_setup_state() {
    local data_json
    data_json=$(api_setup_state_data)
    api_ok "OK" "setup state ready" "$data_json"
}

api_detect_existing() {
    local data_json
    data_json=$(api_setup_state_data)
    api_ok "OK" "existing setup checked" "$data_json"
}

api_preflight() {
    local is_root="false"
    local has_systemctl="false"
    local has_iptables="false"
    local has_haproxy="false"
    local has_curl="false"
    local has_ip="false"
    local has_ss="false"
    local has_xray="false"
    local os_name=""
    local arch_name=""

    if [[ $EUID -eq 0 ]]; then
        is_root="true"
    fi

    if command -v systemctl >/dev/null 2>&1; then has_systemctl="true"; fi
    if command -v iptables >/dev/null 2>&1; then has_iptables="true"; fi
    if command -v haproxy >/dev/null 2>&1; then has_haproxy="true"; fi
    if command -v curl >/dev/null 2>&1; then has_curl="true"; fi
    if command -v ip >/dev/null 2>&1; then has_ip="true"; fi
    if command -v ss >/dev/null 2>&1; then has_ss="true"; fi
    if command -v xray >/dev/null 2>&1; then has_xray="true"; fi

    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        os_name="${NAME:-unknown}"
    else
        os_name="unknown"
    fi
    arch_name=$(uname -m 2>/dev/null || echo "unknown")

    local data_json
    data_json=$(printf '{"is_root":%s,"has_systemctl":%s,"has_iptables":%s,"has_haproxy":%s,"has_xray":%s,"tools":{"curl":%s,"ip":%s,"ss":%s},"platform":{"os":"%s","arch":"%s"}}' \
        "$is_root" "$has_systemctl" "$has_iptables" "$has_haproxy" "$has_xray" "$has_curl" "$has_ip" "$has_ss" \
        "$(json_escape "$os_name")" "$(json_escape "$arch_name")")
    api_ok "OK" "preflight checked" "$data_json"
}

api_install_or_reconfigure() {
    local subcommand="$1"
    shift

    if [[ $EUID -ne 0 ]]; then
        api_fail "PERMISSION_DENIED" "install/reconfigure requires root"
        return 1
    fi

    local ns_subdomain=""
    local network_profile="balanced"
    local tunnel_mode="socks"
    local mtu_value=""
    local adaptive_mtu="true"
    local vless_port=""
    local vless_uuid=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --ns-subdomain)
                if [[ $# -lt 2 || -z "${2:-}" || "${2:-}" == --* ]]; then
                    api_fail "INVALID_ARGUMENT" "missing value for --ns-subdomain"
                    return 1
                fi
                ns_subdomain="$2"
                shift 2
                ;;
            --network-profile)
                if [[ $# -lt 2 || -z "${2:-}" || "${2:-}" == --* ]]; then
                    api_fail "INVALID_ARGUMENT" "missing value for --network-profile"
                    return 1
                fi
                network_profile="$2"
                shift 2
                ;;
            --tunnel-mode)
                if [[ $# -lt 2 || -z "${2:-}" || "${2:-}" == --* ]]; then
                    api_fail "INVALID_ARGUMENT" "missing value for --tunnel-mode"
                    return 1
                fi
                tunnel_mode="$2"
                shift 2
                ;;
            --mtu)
                if [[ $# -lt 2 || -z "${2:-}" || "${2:-}" == --* ]]; then
                    api_fail "INVALID_ARGUMENT" "missing value for --mtu"
                    return 1
                fi
                mtu_value="$2"
                shift 2
                ;;
            --adaptive-mtu)
                if [[ $# -lt 2 || -z "${2:-}" || "${2:-}" == --* ]]; then
                    api_fail "INVALID_ARGUMENT" "missing value for --adaptive-mtu"
                    return 1
                fi
                adaptive_mtu="$2"
                shift 2
                ;;
            --vless-port)
                if [[ $# -lt 2 || -z "${2:-}" || "${2:-}" == --* ]]; then
                    api_fail "INVALID_ARGUMENT" "missing value for --vless-port"
                    return 1
                fi
                vless_port="$2"
                shift 2
                ;;
            --vless-uuid)
                if [[ $# -lt 2 || "${2:-}" == --* ]]; then
                    api_fail "INVALID_ARGUMENT" "missing value for --vless-uuid"
                    return 1
                fi
                vless_uuid="$2"
                shift 2
                ;;
            *)
                api_fail "INVALID_ARGUMENT" "unknown argument: $1"
                return 1
                ;;
        esac
    done

    if [[ -z "$ns_subdomain" ]]; then
        api_fail "INVALID_DOMAIN" "ns-subdomain is required"
        return 1
    fi
    if ! validate_subdomain "$ns_subdomain"; then
        api_fail "INVALID_DOMAIN" "invalid ns-subdomain format"
        return 1
    fi

    case "$network_profile" in
        stable|balanced|lossy|iran-optimized) ;;
        *)
            api_fail "INVALID_PROFILE" "network-profile must be stable|balanced|lossy|iran-optimized"
            return 1
            ;;
    esac
    case "$tunnel_mode" in
        socks|ssh|vless) ;;
        *)
            api_fail "INVALID_TUNNEL_MODE" "tunnel-mode must be socks|ssh|vless"
            return 1
            ;;
    esac
    case "$adaptive_mtu" in
        true|false) ;;
        *)
            api_fail "INVALID_ADAPTIVE_MTU" "adaptive-mtu must be true|false"
            return 1
            ;;
    esac

    if [[ -z "$mtu_value" ]]; then
        mtu_value=$(recommended_mtu_for_profile "$network_profile")
    fi
    if ! validate_mtu "$mtu_value"; then
        api_fail "INVALID_MTU" "mtu must be between 512 and 1232"
        return 1
    fi

    if [[ -z "$vless_port" ]]; then
        vless_port=$(read_config_value "VLESS_PORT")
    fi
    [[ -z "$vless_port" ]] && vless_port="21080"

    if [[ -z "$vless_uuid" ]]; then
        vless_uuid=$(read_config_value "VLESS_UUID")
    fi

    if [[ "$tunnel_mode" == "vless" ]]; then
        if ! validate_tcp_port "$vless_port"; then
            api_fail "INVALID_VLESS_PORT" "vless-port must be 1..65535"
            return 1
        fi
        if [[ -z "$vless_uuid" ]]; then
            vless_uuid=$(generate_vless_uuid)
        fi
        if ! validate_uuid "$vless_uuid"; then
            api_fail "INVALID_VLESS_UUID" "vless-uuid must be a valid UUID"
            return 1
        fi
    fi

    if ! command -v systemctl >/dev/null 2>&1; then
        api_fail "SYSTEMD_UNAVAILABLE" "systemctl not found"
        return 1
    fi

    NS_SUBDOMAIN="$ns_subdomain"
    NETWORK_PROFILE="$network_profile"
    TUNNEL_MODE="$tunnel_mode"
    MTU_VALUE="$mtu_value"
    ADAPTIVE_MTU="$adaptive_mtu"
    VLESS_PORT="$vless_port"
    VLESS_UUID="$vless_uuid"
    if [[ "$ADAPTIVE_MTU" == "true" ]]; then
        MTU_CANDIDATES=$(build_mtu_candidates "$MTU_VALUE" "$NETWORK_PROFILE")
    else
        MTU_CANDIDATES="$MTU_VALUE"
    fi

    detect_os
    detect_arch
    check_required_tools
    apply_network_tuning "$NETWORK_PROFILE"
    download_dnstt_server
    create_dnstt_user
    generate_keys
    save_config
    configure_firewall

    if [[ "$TUNNEL_MODE" = "socks" ]]; then
        stop_vless_service
        setup_dante
    elif [[ "$TUNNEL_MODE" = "vless" ]]; then
        if systemctl is-active --quiet danted 2>/dev/null; then
            systemctl stop danted || true
            systemctl disable danted || true
        fi
        if ! setup_vless; then
            local error_code="${VLESS_LAST_ERROR_CODE:-XRAY_SERVICE_FAILED}"
            api_fail "$error_code" "failed to setup vless service"
            return 1
        fi
    else
        stop_vless_service
        if systemctl is-active --quiet danted 2>/dev/null; then
            systemctl stop danted || true
            systemctl disable danted || true
        fi
    fi

    create_systemd_service
    create_health_monitor
    systemctl start dnstt-server

    local data_json
    data_json=$(api_setup_state_data)
    if [[ "$subcommand" = "install" ]]; then
        api_ok "OK" "installation completed" "$data_json"
    else
        api_ok "OK" "reconfiguration completed" "$data_json"
    fi
}

api_service_status() {
    local active="unknown"
    local enabled="unknown"
    if ! command -v systemctl >/dev/null 2>&1; then
        api_fail "SYSTEMD_UNAVAILABLE" "systemctl not found"
        return 1
    fi
    active=$(systemctl is-active dnstt-server 2>/dev/null || true)
    enabled=$(systemctl is-enabled dnstt-server 2>/dev/null || true)
    [[ -z "$active" ]] && active="unknown"
    [[ -z "$enabled" ]] && enabled="unknown"
    local data_json
    data_json=$(printf '{"service":"dnstt-server","active":"%s","enabled":"%s"}' "$(json_escape "$active")" "$(json_escape "$enabled")")
    api_ok "OK" "service status fetched" "$data_json"
}

api_service_action() {
    local action="$1"
    if [[ $EUID -ne 0 ]]; then
        api_fail "PERMISSION_DENIED" "service action requires root"
        return 1
    fi
    if ! command -v systemctl >/dev/null 2>&1; then
        api_fail "SYSTEMD_UNAVAILABLE" "systemctl not found"
        return 1
    fi
    case "$action" in
        start|stop|restart) ;;
        *)
            api_fail "INVALID_ACTION" "action must be start|stop|restart"
            return 1
            ;;
    esac
    if ! systemctl "$action" dnstt-server; then
        api_fail "SERVICE_ACTION_FAILED" "failed to ${action} dnstt-server"
        return 1
    fi
    api_service_status
}

LB_DIR="/etc/dnstt/lb"
LB_TARGETS_FILE="${LB_DIR}/targets.json"
LB_STATE_FILE="${LB_DIR}/state.env"
HAPROXY_CONFIG_FILE="/etc/haproxy/haproxy.cfg"

ensure_haproxy_installed() {
    if command -v haproxy >/dev/null 2>&1; then
        return 0
    fi
    detect_os
    install_dependencies "haproxy"
    command -v haproxy >/dev/null 2>&1
}

write_haproxy_config() {
    local listen_port="$1"
    local targets_json="$2"
    mkdir -p "$LB_DIR"

    local servers_block
if ! servers_block=$(python3 - "$targets_json" <<'PY'
import json
import re
import sys

try:
    raw = json.loads(sys.argv[1])
except Exception:
    print("INVALID_JSON", file=sys.stderr)
    sys.exit(1)

if not isinstance(raw, list) or not raw:
    print("TARGETS_MUST_BE_ARRAY", file=sys.stderr)
    sys.exit(1)

index = 0
lines = []
for item in raw:
    if not isinstance(item, dict):
        continue
    enabled = item.get("enabled", True)
    if not enabled:
        continue
    raw_name = str(item.get("name", f"be{index+1}")).strip() or f"be{index+1}"
    name = re.sub(r"[^a-zA-Z0-9_.-]", "-", raw_name)
    if not name:
        name = f"be{index+1}"
    host = str(item.get("host", "")).strip()
    port = item.get("port")
    weight = item.get("weight", 1)
    if not host:
        continue
    if any(ch.isspace() for ch in host):
        continue
    try:
        port = int(port)
        weight = int(weight)
    except Exception:
        continue
    if port < 1 or port > 65535 or weight < 1:
        continue
    index += 1
    lines.append(f"    server {name} {host}:{port} check weight {weight}")

if not lines:
    print("NO_ENABLED_TARGETS", file=sys.stderr)
    sys.exit(2)

print("\n".join(lines))
PY
); then
        return 1
    fi

    if [[ ! -f "${HAPROXY_CONFIG_FILE}.oreyzon.bak" && -f "$HAPROXY_CONFIG_FILE" ]]; then
        cp "$HAPROXY_CONFIG_FILE" "${HAPROXY_CONFIG_FILE}.oreyzon.bak"
    fi

    cat > "$HAPROXY_CONFIG_FILE" << EOF
global
    daemon
    maxconn 2048
    log /dev/log local0

defaults
    mode tcp
    timeout connect 5s
    timeout client 1m
    timeout server 1m
    log global

frontend dnstt_lb_frontend
    bind 127.0.0.1:${listen_port}
    default_backend dnstt_lb_backend

backend dnstt_lb_backend
    balance roundrobin
    option tcp-check
${servers_block}
EOF
}

api_lb_list() {
    local enabled="false"
    local listen_port=""
    local direct_target_port=""
    local targets_json="[]"
    local service_active="unknown"

    if [[ -f "$LB_STATE_FILE" ]]; then
        # shellcheck disable=SC1090
        . "$LB_STATE_FILE"
        enabled="${LB_ENABLED:-false}"
        listen_port="${LB_LISTEN_PORT:-}"
        direct_target_port="${DIRECT_TARGET_PORT:-}"
    fi

    if [[ -f "$LB_TARGETS_FILE" ]]; then
        if command -v python3 >/dev/null 2>&1; then
            targets_json=$(python3 - "$LB_TARGETS_FILE" <<'PY'
import json
import sys
from pathlib import Path

try:
    content = Path(sys.argv[1]).read_text(encoding="utf-8")
    parsed = json.loads(content)
    if isinstance(parsed, list):
        print(json.dumps(parsed, separators=(",", ":")))
    else:
        print("[]")
except Exception:
    print("[]")
PY
)
        else
            targets_json="[]"
        fi
    fi

    if command -v systemctl >/dev/null 2>&1; then
        service_active=$(systemctl is-active haproxy 2>/dev/null || true)
        [[ -z "$service_active" ]] && service_active="unknown"
    fi

    local data_json
    data_json=$(printf '{"enabled":%s,"listen_port":%s,"algorithm":"weighted_round_robin","targets":%s,"state":{"direct_target_port":"%s","haproxy_active":"%s"}}' \
        "$enabled" "${listen_port:-null}" "${targets_json:-[]}" "$(json_escape "$direct_target_port")" "$(json_escape "$service_active")")
    api_ok "OK" "lb state fetched" "$data_json"
}

api_lb_apply() {
    if [[ $EUID -ne 0 ]]; then
        api_fail "PERMISSION_DENIED" "lb apply requires root"
        return 1
    fi
    local listen_port=""
    local algorithm="wrr"
    local targets_json=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --listen-port)
                listen_port="$2"
                shift 2
                ;;
            --algorithm)
                algorithm="$2"
                shift 2
                ;;
            --targets-json)
                targets_json="$2"
                shift 2
                ;;
            *)
                api_fail "INVALID_ARGUMENT" "unknown argument: $1"
                return 1
                ;;
        esac
    done

    if [[ "$algorithm" != "wrr" ]]; then
        api_fail "INVALID_ALGORITHM" "algorithm must be wrr"
        return 1
    fi
    if [[ -z "$listen_port" || ! "$listen_port" =~ ^[0-9]+$ || "$listen_port" -lt 1 || "$listen_port" -gt 65535 ]]; then
        api_fail "INVALID_PORT" "listen-port must be 1..65535"
        return 1
    fi
    if [[ -z "$targets_json" ]]; then
        api_fail "INVALID_TARGETS" "targets-json is required"
        return 1
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        api_fail "DEPENDENCY_FAIL" "python3 is required for lb validation"
        return 1
    fi

    if ! ensure_haproxy_installed; then
        api_fail "DEPENDENCY_FAIL" "haproxy installation failed"
        return 1
    fi

    if ! write_haproxy_config "$listen_port" "$targets_json"; then
        api_fail "INVALID_TARGETS" "targets-json invalid or no enabled targets"
        return 1
    fi

    mkdir -p "$LB_DIR"
    printf '%s\n' "$targets_json" > "$LB_TARGETS_FILE"

    local current_target
    current_target=$(read_runtime_value "DNSTT_TARGET_PORT")
    if [[ -z "$current_target" ]]; then
        current_target="22"
    fi

    local direct_target="$current_target"
    if [[ -f "$LB_STATE_FILE" ]]; then
        # shellcheck disable=SC1090
        . "$LB_STATE_FILE"
        if [[ -n "${DIRECT_TARGET_PORT:-}" ]]; then
            direct_target="$DIRECT_TARGET_PORT"
        fi
    fi

    cat > "$LB_STATE_FILE" << EOF
LB_ENABLED=true
LB_LISTEN_PORT=${listen_port}
LB_ALGORITHM=wrr
DIRECT_TARGET_PORT=${direct_target}
UPDATED_AT=$(date +%s)
EOF

    if grep -q '^DNSTT_TARGET_PORT=' "$RUNTIME_ENV_FILE" 2>/dev/null; then
        sed -i -E "s/^DNSTT_TARGET_PORT=.*/DNSTT_TARGET_PORT=${listen_port}/" "$RUNTIME_ENV_FILE"
    else
        echo "DNSTT_TARGET_PORT=${listen_port}" >> "$RUNTIME_ENV_FILE"
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload || true
        systemctl enable haproxy || true
        systemctl restart haproxy || {
            api_fail "LB_SERVICE_FAIL" "failed to restart haproxy"
            return 1
        }
        systemctl restart dnstt-server || true
    fi

    api_lb_list
}

api_lb_disable() {
    if [[ $EUID -ne 0 ]]; then
        api_fail "PERMISSION_DENIED" "lb disable requires root"
        return 1
    fi
    local direct_target="22"
    if [[ -f "$LB_STATE_FILE" ]]; then
        # shellcheck disable=SC1090
        . "$LB_STATE_FILE"
        if [[ -n "${DIRECT_TARGET_PORT:-}" ]]; then
            direct_target="$DIRECT_TARGET_PORT"
        fi
    fi

    if grep -q '^DNSTT_TARGET_PORT=' "$RUNTIME_ENV_FILE" 2>/dev/null; then
        sed -i -E "s/^DNSTT_TARGET_PORT=.*/DNSTT_TARGET_PORT=${direct_target}/" "$RUNTIME_ENV_FILE"
    else
        echo "DNSTT_TARGET_PORT=${direct_target}" >> "$RUNTIME_ENV_FILE"
    fi

    mkdir -p "$LB_DIR"
    cat > "$LB_STATE_FILE" << EOF
LB_ENABLED=false
LB_LISTEN_PORT=
LB_ALGORITHM=wrr
DIRECT_TARGET_PORT=${direct_target}
UPDATED_AT=$(date +%s)
EOF

    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop haproxy || true
        systemctl restart dnstt-server || true
    fi
    api_lb_list
}

handle_api_mode() {
    API_MODE=true
    local subcommand="${1:-}"
    shift || true

    case "$subcommand" in
        setup-state)
            api_setup_state
            ;;
        detect-existing)
            api_detect_existing
            ;;
        preflight)
            api_preflight
            ;;
        install)
            api_install_or_reconfigure "install" "$@"
            ;;
        reconfigure)
            api_install_or_reconfigure "reconfigure" "$@"
            ;;
        service-status)
            api_service_status
            ;;
        service-action)
            if [[ "${1:-}" != "--action" || -z "${2:-}" ]]; then
                api_fail "INVALID_ARGUMENT" "usage: service-action --action start|stop|restart"
                return 1
            fi
            api_service_action "$2"
            ;;
        lb-list)
            api_lb_list
            ;;
        lb-apply)
            api_lb_apply "$@"
            ;;
        lb-disable)
            api_lb_disable
            ;;
        *)
            api_fail "UNKNOWN_COMMAND" "unknown api command: ${subcommand}"
            return 1
            ;;
    esac
}

# Main function
main() {
    resolve_current_script_path

    # If not running from installed location (curl/GitHub), install the script first
    if [ "$CURRENT_SCRIPT_PATH" != "$SCRIPT_INSTALL_PATH" ]; then
        print_status "Installing dnstt-deploy script..."
        install_script
        print_status "Starting dnstt server setup..."
    else
        # Running from installed location - check for updates and show menu
        check_for_updates
        handle_menu
        # If we reach here, user chose option 1 (Install/Reconfigure), so continue
        print_status "Starting dnstt server installation/reconfiguration..."
    fi

    # Detect OS and architecture
    detect_os
    detect_arch

    # Check and install required tools
    check_required_tools

    # Get user input
    get_user_input

    # Apply system-level network tuning for UDP tunnel traffic
    apply_network_tuning "$NETWORK_PROFILE"

    # Download and verify dnstt-server
    download_dnstt_server

    # Create dnstt user
    create_dnstt_user

    # Generate keys
    generate_keys

    # Save configuration after keys are generated
    save_config

    # Configure firewall and iptables
    configure_firewall

    # Setup tunnel mode specific configurations
    if [ "$TUNNEL_MODE" = "socks" ]; then
        stop_vless_service
        setup_dante
    elif [ "$TUNNEL_MODE" = "vless" ]; then
        if systemctl is-active --quiet danted 2>/dev/null; then
            print_status "Switching to VLESS mode - stopping Dante service..."
            systemctl stop danted || true
            systemctl disable danted || true
        fi
        if ! setup_vless; then
            print_error "VLESS setup failed"
            exit 1
        fi
    else
        stop_vless_service
        # If switching from SOCKS to SSH, stop and disable Dante
        if systemctl is-active --quiet danted 2>/dev/null; then
            print_status "Switching from SOCKS to SSH mode - stopping Dante service..."
            systemctl stop danted || true
            systemctl disable danted || true
        fi
    fi

    # Create systemd service
    create_systemd_service

    # Create service health monitor
    create_health_monitor

    # Start services
    start_services

    # Display final information
    display_final_info
}

# Run api mode or interactive mode
if [[ "${1:-}" == "api" ]]; then
    shift
    handle_api_mode "$@"
else
    main "$@"
fi
