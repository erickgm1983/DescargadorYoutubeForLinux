#!/bin/bash

set -euo pipefail

# ==============================
# INSTALACIÓN PRIORITARIA DE ZENITY
# ==============================
if ! command -v zenity >/dev/null 2>&1; then
    echo ">> Zenity no está instalado. Instalando ahora..."
    sudo apt update
    sudo apt install -y zenity
fi

# ytdlp.sh - Descargador gráfico con Zenity, Tor, recodificación y fallback de calidades

set -euo pipefail

# ==============================
# 0) AUTO INSTALACIÓN (APT)
# ==============================
instalar_requisitos() {
    if ! command -v zenity >/dev/null 2>&1 || \
       ! command -v yt-dlp >/dev/null 2>&1 || \
       ! command -v ffmpeg >/dev/null 2>&1 || \
       ! command -v tor >/dev/null 2>&1; then

        zenity --question --title="Instalar requisitos" \
            --text="Se necesitan: yt-dlp, ffmpeg, tor y zenity.\n¿Deseas instalarlos ahora con apt?" \
            --ok-label="Instalar" --cancel-label="Cancelar" || exit 1

        # Puede pedir contraseña sudo
        x-terminal-emulator -e bash -lc 'sudo apt update -y && sudo apt install -y yt-dlp ffmpeg tor zenity' \
            || { zenity --error --text="No se pudieron instalar requisitos con apt."; exit 1; }
    fi
}
instalar_requisitos

# ==============================
# 1) AJUSTES GENERALES
# ==============================
APPNAME="Nexus YT-DLP GUI"
mkdir -p "MP3" "MKV" "TOR" "LOGS"

LOG_FAIL="LOGS/log.txt"
touch "$LOG_FAIL"

# Detección de cookies de navegador (por orden de preferencia)
detectar_cookies() {
    local browsers=("firefox" "google-chrome" "chromium" "brave-browser" "opera")
    for b in "${browsers[@]}"; do
        if command -v "$b" >/dev/null 2>&1; then
            echo "--cookies-from-browser=$b"
            return 0
        fi
    done
    echo ""  # sin cookies
}

COOKIES_ARG="$(detectar_cookies)"

# ==============================
# 2) SOPORTE TOR
# ==============================
TOR_PROXY="--proxy http://localhost:9150"  # activado solo si el usuario lo elige
USAR_TOR="0"
TOR_PID=""

iniciar_tor() {
    if [ "$USAR_TOR" = "1" ]; then
        # Intentar levantar tor en segundo plano si no está
        if ! pgrep -x tor >/dev/null 2>&1; then
            tor >/dev/null 2>&1 &
            TOR_PID=$!
            # Espera breve para que abra el puerto
            sleep 5
        fi
    fi
}

detener_tor() {
    if [ -n "${TOR_PID:-}" ]; then
        kill "$TOR_PID" >/dev/null 2>&1 || true
    fi
}
trap detener_tor EXIT

# ==============================
# 3) UTILIDADES
# ==============================
preguntar_tor() {
    zenity --question --title="$APPNAME" \
        --text="¿Deseas usar Tor (proxy) para esta descarga?\nSi falla, se intentará sin Tor automáticamente." \
        --ok-label="Usar Tor" --cancel-label="No usar Tor"
    if [ $? -eq 0 ]; then USAR_TOR="1"; else USAR_TOR="0"; fi
}

pedir_url() {
    local url
    url=$(zenity --entry --title="$APPNAME" --text="Pega la URL del video o lista:")
    echo "${url:-}"
}

mostrar_menu_principal() {
    zenity --list --title="$APPNAME" \
        --text="¿Qué deseas hacer?" \
        --column="Opción" --column="Descripción" \
        1 "Seleccionar calidad (SD/HD/FHD/2K/4K/MP3)" \
        2 "Modo Turbo (mejor calidad disponible)" \
        3 "Salir"
}

mostrar_menu_calidad() {
    zenity --list --title="$APPNAME - Seleccionar calidad" \
        --text="Elige una calidad. Si no está disponible, el sistema intentará calidades inferiores automáticamente." \
        --column="Opción" --column="Calidad" \
        SD  "480p o menos  [MP4 recode]" \
        HD  "720p o menos  [MP4 recode]" \
        FHD "1080p o menos [MP4 recode]" \
        2K  "1440p o menos [MKV]" \
        4K  "2160p o menos [MKV]" \
        MP3 "Audio MP3 (bestaudio)"
}

# ==============================
# 4) FORMATOS Y POLÍTICA DE ARCHIVO
# ==============================
# Definimos cadenas de formato por calidad (video+audio). Usamos mejores códecs habituales.
# Para la degradación, daremos una lista de intentos por cada opción.
format_chain_by_quality() {
    local q="$1"
    case "$q" in
        SD)
            # ≤480p, contenedor MP4 final
            echo "bv*[height<=480]+ba/b[height<=480]" ;;
        HD)
            # ≤720p, contenedor MP4 final
            echo "bv*[height<=720]+ba/b[height<=720]" ;;
        FHD)
            # ≤1080p, contenedor MP4 final
            echo "bv*[height<=1080]+ba/b[height<=1080]" ;;
        2K)
            # ≤1440p, MKV final
            echo "bv*[height<=1440]+ba/b[height<=1440]" ;;
        4K)
            # ≤2160p, MKV final
            echo "bv*[height<=2160]+ba/b[height<=2160]" ;;
        MP3)
            echo "bestaudio/bestaudio*"
            ;;
    esac
}

# Lista de degradación por orden (si falla una, probamos la siguiente)
degradation_order() {
    local q="$1"
    case "$q" in
        4K) echo "4K 2K FHD HD SD" ;;
        2K) echo "2K FHD HD SD" ;;
        FHD) echo "FHD HD SD" ;;
        HD) echo "HD SD" ;;
        SD) echo "SD" ;;
        MP3) echo "MP3" ;;
    esac
}

# ==============================
# 5) DESCARGA
# ==============================
descargar_video() {
    local url="$1"
    local quality="$2"

    local chain
    local try_list
    try_list=$(degradation_order "$quality")

    local base_args=(-o "%(title).200B [%(resolution)s] [%(id)s].%(ext)s" \
                     --merge-output-format mkv \
                     --no-continue --no-overwrites \
                     --no-part \
                     --restrict-filenames \
                     --no-playlist)
    # Cookies si están disponibles
    if [ -n "$COOKIES_ARG" ]; then base_args+=("$COOKIES_ARG"); fi

    # Proxy si usuario eligió Tor
    local proxy_args=()
    if [ "$USAR_TOR" = "1" ]; then proxy_args=($TOR_PROXY); fi

    # Recodificación / destinos según calidad
    # ≤720p → MP4; >720p → MKV
    local recode_args=()
    local dest_dir="MKV"
    case "$quality" in
        SD|HD|FHD) recode_args=(--recode mp4); dest_dir="MKV" ;;  # guardamos en MKV/MP4 final igualmente
        2K|4K)     recode_args=(); dest_dir="MKV" ;;
        MP3)       dest_dir="MP3" ;;
    esac

    # Ajustar plantilla de salida para carpetas
    if [ "$quality" = "MP3" ]; then
        base_args=(-o "MP3/%(title).200B [%(id)s].%(ext)s" \
                   --extract-audio --audio-format mp3 --audio-quality 0 \
                   --no-continue --no-overwrites --no-part --restrict-filenames --no-playlist)
    else
        base_args=(-o "$dest_dir/%(title).200B [%(resolution)s] [%(id)s].%(ext)s" \
                   --merge-output-format mkv \
                   --no-continue --no-overwrites --no-part --restrict-filenames --no-playlist)
    fi

    # Intentar con Tor si aplica
    iniciar_tor

    local ok=0
    local chosen=""
    for q in $try_list; do
        chain="$(format_chain_by_quality "$q")"
        if [ "$q" = "MP3" ]; then
            if yt-dlp "${proxy_args[@]}" ${COOKIES_ARG:+$COOKIES_ARG} "${base_args[@]}" -f "$chain" "$url"; then
                ok=1; chosen="$q"; break
            fi
        else
            if yt-dlp "${proxy_args[@]}" ${COOKIES_ARG:+$COOKIES_ARG} "${base_args[@]}" -f "$chain" "$url" "${recode_args[@]}"; then
                ok=1; chosen="$q"; break
            fi
        fi
    done

    # Si falló con Tor, reintentar sin Tor automáticamente
    if [ "$ok" -eq 0 ] && [ "$USAR_TOR" = "1" ]; then
        proxy_args=()
        for q in $try_list; do
            chain="$(format_chain_by_quality "$q")"
            if [ "$q" = "MP3" ]; then
                if yt-dlp ${COOKIES_ARG:+$COOKIES_ARG} "${base_args[@]}" -f "$chain" "$url"; then
                    ok=1; chosen="$q"; break
                fi
            else
                if yt-dlp ${COOKIES_ARG:+$COOKIES_ARG} "${base_args[@]}" -f "$chain" "$url" "${recode_args[@]}"; then
                    ok=1; chosen="$q"; break
                fi
            fi
        done
    fi

    if [ "$ok" -eq 1 ]; then
        zenity --info --title="$APPNAME" --text="Descarga finalizada.\nCalidad utilizada: $chosen"
    else
        echo "$(date '+%Y-%m-%d %H:%M:%S') | Fallo descarga | URL: $url | Quality: $quality | TOR:$USAR_TOR | Cookies:${COOKIES_ARG:-none}" >> "$LOG_FAIL"
        zenity --error --title="$APPNAME" --text="No se pudo descargar el contenido.\nSe registró el error en $LOG_FAIL"
    fi
}

modo_turbo() {
    local url
    url=$(pedir_url)
    [ -z "$url" ] && exit 0
    preguntar_tor
    # Turbo: mejor disponible → seguimos política de contenedor:
    # si resulta ser ≤720p aplicará recodificación a mp4; si >720p quedará MKV
    # Implementamos con degradación desde 4K hacia abajo.
    descargar_video "$url" "4K"
}

seleccionar_calidad() {
    local url quality
    url=$(pedir_url)
    [ -z "$url" ] && return 0

    quality=$(mostrar_menu_calidad)
    [ -z "$quality" ] && return 0

    if [ "$quality" != "MP3" ]; then
        preguntar_tor
    else
        USAR_TOR="0"  # MP3 sin Tor por simplicidad (más propenso a throttling con Tor)
    fi

    descargar_video "$url" "$quality"
}

# ==============================
# 6) LOOP PRINCIPAL (GUI)
# ==============================
while true; do
    choice=$(mostrar_menu_principal) || exit 0
    case "$choice" in
        1) seleccionar_calidad ;;
        2) modo_turbo ;;
        3) exit 0 ;;
        *) zenity --warning --title="$APPNAME" --text="Opción no válida." ;;
    esac
done
