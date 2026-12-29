#!/bin/bash
# Compila la versión Release, la instala en Aplicaciones y borra lo que ya no hace falta:
# la versión instalada antes y todo lo compilado (Debug, Release e índices).
# Uso: scripts/instalar.sh [carpeta de destino]
set -euo pipefail
# Antes de cambiar de carpeta: el destino puede ser relativo a donde estás.
folder=$(cd "${1:-/Applications}" && pwd)
cd "$(dirname "$0")/.."

project="$PWD/VOTkraken.xcodeproj"
target="$folder/VOTkraken.app"
new="$target.nueva"
log=$(mktemp -t votkraken-instalar)
trap 'rm -rf "$new"' EXIT

# La versión sale de la última etiqueta (v1.2 → 1.2); sin etiquetas, vale la del proyecto.
tag=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)
version=$(sed -nE 's/^v([0-9]+(\.[0-9]+)*).*/\1/p' <<< "$tag")
settings=(CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD 2>/dev/null || echo 1)")
if [ -n "$version" ]; then settings+=(MARKETING_VERSION="$version"); fi

echo "Compilando la versión Release ${version:-del proyecto}…"
if ! xcodebuild -project "$project" -scheme VOTkraken -configuration Release \
    -destination 'platform=macOS' -derivedDataPath build "${settings[@]}" build > "$log" 2>&1; then
    grep -E 'error:' "$log" || tail -20 "$log"
    echo "No se ha instalado nada. Detalles en $log" >&2
    exit 1
fi

# Primero la copia completa y comprobada; la versión anterior no se toca hasta entonces.
rm -rf "$new"
ditto build/Build/Products/Release/VOTkraken.app "$new"
# Con un certificado, macOS reconoce cada versión como la misma app y no vuelve a pedir el llavero.
identity=$(security find-identity -v -p codesigning | awk '/"Apple Development|"Developer ID Application/ { print $2; exit }')
if [ -n "$identity" ]; then
    codesign --force --sign "$identity" --preserve-metadata=entitlements,flags "$new"
    echo "Firmada con tu certificado."
else
    echo "Sin certificado de desarrollo: macOS puede volver a pedir permiso para el llavero."
fi
codesign --verify --deep --strict "$new"

# Una app abierta no se cierra a la fuerza: puede tener git en marcha.
is_open() {
    local running
    running=$(ps -axo comm=)
    # Sin tubería: con pipefail, grep -q la cortaría y parecería que no está abierta.
    grep -qxF -e "$target/Contents/MacOS/VOTkraken" -e "$PWD/build/Build/Products/Release/VOTkraken.app/Contents/MacOS/VOTkraken" \
        -e "$PWD/build/Build/Products/Debug/VOTkraken.app/Contents/MacOS/VOTkraken" <<< "$running"
}
if is_open; then
    echo "Cierra VOTkraken para terminar de instalar…"
    while is_open; do sleep 1; done
fi

rm -rf "$target"
mv "$new" "$target"
echo "Instalada en $target"

# Solo carpetas que Xcode creó para este proyecto; se vuelven a generar al compilar.
belongs() { [ "$(plutil -extract WorkspacePath raw "$1/info.plist" 2>/dev/null)" = "$project" ]; }
clean() {
    belongs "$1" || return 0
    size=$(du -sh "$1" | cut -f1 | tr -d ' ')
    rm -rf "$1"
    echo "Borrado $1 ($size)"
}
clean "$PWD/build"
if pgrep -xq Xcode; then
    echo "Xcode está abierto: su carpeta de compilación no se toca."
else
    for folder in "$HOME/Library/Developer/Xcode/DerivedData"/VOTkraken-*; do clean "$folder"; done
fi
rm -f "$log"
