# VOTkraken

Cliente Git nativo para macOS, escrito en SwiftUI e inspirado en GitKraken.

## Requisitos

- macOS 15 o posterior
- Xcode 16 o posterior
- `git` instalado (Homebrew o Command Line Tools)

## Uso

Abre `VOTkraken.xcodeproj` y ejecuta el esquema `VOTkraken`. Para abrir un repositorio al arrancar, pasa los argumentos `-openRepo /ruta/al/repo`.

Las credenciales no se piden en la app: se usan el *credential helper* de git y el agente SSH.

## Estructura

- `VOTkraken/Git`: ejecución de `git`, parsers, diffs y cálculo del grafo. Sin dependencias de UI.
- `VOTkraken/App`: estado de la app (`AppModel`) y de cada repositorio (`RepositoryStore`).
- `VOTkraken/Views`: vistas SwiftUI.
- `VOTkrakenTests`: tests unitarios y de integración con repositorios git temporales.

## Tests

```bash
xcodebuild -project VOTkraken.xcodeproj -scheme VOTkraken -destination 'platform=macOS' test
```
