# VOTkraken

Cliente Git nativo para macOS, escrito en SwiftUI e inspirado en GitKraken.

## Requisitos

- macOS 15 o posterior
- Xcode 16 o posterior
- `git`. Si falta, la app ofrece instalarlo con Homebrew o con las herramientas de Apple

## Uso

Abre `VOTkraken.xcodeproj` y ejecuta el esquema `VOTkraken`. Para abrir un repositorio al arrancar, pasa los argumentos `-openRepo /ruta/al/repo`.

Para las pull requests de repositorios privados, o para publicar revisiones, inicia sesión en GitHub o GitLab en Ajustes (⌘,), o guarda ahí un token. Bitbucket y los servidores propios solo admiten token. Los servidores propios se añaden en la misma pantalla.

La app está en español e inglés y sigue el idioma del sistema. Los textos se escriben en español en el código y su traducción está en `VOTkraken/Localizable.xcstrings`.

Las credenciales de git no se piden en la app: se usan el *credential helper* de git y el agente SSH.

## Repositorios grandes

El grafo carga los commits por páginas de 1.500 y sigue al bajar. Al preparar archivos no hay límite de cantidad, y los diffs de más de 40 MB se avisan en vez de abrirse.

## Instalar

```bash
scripts/instalar.sh
```

Compila la versión Release y la deja en Aplicaciones. Después borra la versión anterior y todo lo compilado (Debug, Release e índices), así que la siguiente compilación empieza de cero. En VS Code es la tarea «Instalar en Aplicaciones». Si hay un certificado «Apple Development» en el llavero, firma la app con él, y así macOS no vuelve a pedir permiso para el llavero en cada versión.

El número de versión sale de la última etiqueta: con `v1.3`, la app dice 1.3.

Para abrir un repositorio desde la terminal, elige **VOTkraken → Instalar el comando votkraken…** en la app y después:

```bash
votkraken .
```

## Estructura

- `VOTkraken/Git`: ejecución de `git`, parsers, diffs y cálculo del grafo. Sin dependencias de UI.
- `VOTkraken/AI`: mensajes de commit con el modelo de Apple, en el propio Mac (macOS 26 y Apple Intelligence).
- `VOTkraken/Codemap`: relaciones aproximadas entre archivos, diagrama por capas y mapa por tamaño.
- `VOTkraken/GitHub`: clientes de GitHub, GitLab y Bitbucket, tokens en el llavero y borradores de revisión.
- `VOTkraken/App`: estado de la app (`AppModel`) y de cada repositorio (`RepositoryStore`, repartido por temas en `RepositoryStore+*.swift`).
- `VOTkraken/Views`: vistas SwiftUI.
- `VOTkrakenTests`: tests unitarios y de integración con repositorios git temporales.
- `VOTkrakenUITests`: tests de interfaz y de accesibilidad.

El trabajo pendiente está en [TAREAS.md](TAREAS.md).

## Tests

```bash
xcodebuild -project VOTkraken.xcodeproj -scheme VOTkraken -destination 'platform=macOS' test
```

Los tests de interfaz usan el esquema `VOTkrakenUI`. Mueven el ratón y macOS pide permiso para automatizar la interfaz. Se ejecutan con otro identificador de app, así que no tocan tus preferencias.

```bash
xcodebuild -project VOTkraken.xcodeproj -scheme VOTkrakenUI -destination 'platform=macOS' test
```
