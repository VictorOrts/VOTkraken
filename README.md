<div align="center">

<img src="VOTkraken/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="128" alt="Icono de VOTkraken">

# VOTkraken

**Un cliente Git nativo para macOS que enseña qué va a pasar antes de que pase.**

macOS 15 o posterior · Swift 6 y SwiftUI · Sin dependencias · En español e inglés

[Read this in English](README.en.md)

</div>

![El grafo de commits, con las ramas a la izquierda y el detalle del commit a la derecha](docs/images/graph-es.png)

VOTkraken usa el `git` que ya tienes instalado, con tu configuración, tus hooks y tus claves. No guarda nada en un formato propio: puedes alternar con la terminal cuando quieras y la app se actualiza sola.

- [Qué hace](#qué-hace)
- [Instalación](#instalación)
- [Primeros pasos](#primeros-pasos)
- [Privacidad y seguridad](#privacidad-y-seguridad)
- [Desarrollo](#desarrollo)

## Qué hace

### El día a día

- **Grafo de commits** con sus ramas y etiquetas. Se busca por mensaje, autor, archivo o contenido, y carga más commits al bajar.
- **Preparar por archivos, fragmentos o líneas sueltas**, con las palabras cambiadas resaltadas y el diff unificado o a dos lados.
- **Deshacer y rehacer** commits, merges, resets, rebases y cambios de rama, con aviso si ya los habías enviado.
- **Lo que descartas no se pierde**: queda una copia 30 días, para compararla o recuperarla. También de los stashes eliminados.
- **Arrastrar una rama sobre otra** para fusionarla o hacer rebase, y commits sobre commits para ordenarlos o unirlos.
- **Avisos a tiempo**: conflictos antes de fusionar o hacer rebase, y contraseñas o archivos enormes antes de hacer commit.
- Stash parcial, worktrees, submódulos, Git LFS, Git Flow, bisect guiado, reflog, parches, `.gitignore` y firma de commits.

![Cambios sin commit, con el diff de un archivo y el mensaje del commit](docs/images/changes-es.png)

### Tentáculo: comparar y combinar

Las dos versiones enteras, cara a cara, con curvas que unen cada cambio. Distingue lo añadido, lo quitado, lo modificado y lo que solo se ha movido de sitio. Desde ahí se copian cambios de un lado a otro, se combinan dos versiones bloque a bloque y se resuelven los conflictos de una fusión con el resultado a la vista. También compara dos archivos cualesquiera, y dos carpetas, ramas o etiquetas como un árbol.

![Tentáculo comparando dos versiones de un archivo](docs/images/tentacle-es.png)

### Tinta: la vida de un archivo

Una línea del tiempo que recorre todas las versiones de un archivo, aunque haya cambiado de nombre. Cada línea lleva el color de quien la escribió o de cuándo se escribió, y con un clic vas al commit donde nació.

![Tinta, con cada línea del color de su autor](docs/images/ink-es.png)

### Codemap: el proyecto de un vistazo

Un diagrama de carpetas y archivos con flechas de quién usa a quién, las dependencias circulares marcadas y los archivos a los que puede afectar un cambio. Se le añaden notas y recorridos guiados para enseñar el código a otra persona. Lee Swift, Kotlin, Java, C#, Rust, Dart, Python, JavaScript, TypeScript, CSS y la familia de C. Las relaciones son aproximadas: salen de leer el texto, no de compilar.

![Codemap de un proyecto pequeño](docs/images/codemap-es.png)

### Pull requests e issues

- **Los checks en directo**: cuántos faltan, por qué paso va cada uno y cuánto lleva. Se actualizan solos.
- **Fusionar cuando pasen**: elige el método y sigue con lo tuyo. Si un check falla, aparecen conflictos o alguien envía otro commit, no se fusiona y te lo dice.
- **Repetir** un check que ha fallado y leer su registro sin salir de la app.
- **Revisar** con comentarios por línea, archivos vistos, sugerencias aplicables, hilos resueltos y aprobación.
- **Pull requests apiladas**, issues con sus comentarios, y una rama nueva a partir de una issue.

![Una pull request con sus checks en marcha](docs/images/review-es.png)

| | GitHub | GitLab | Bitbucket |
| --- | :---: | :---: | :---: |
| Inicio de sesión en el navegador | Sí | Sí | Con token |
| Pull requests, revisión y fusión | Sí | Sí | Sí |
| Estado de los checks | Sí | Sí | Sí |
| Pasos de un check en marcha | Sí | No | No |
| Repetir un check | Sí | Sí | No |
| Issues | Sí | Sí | No |
| Servidor propio, con token | Sí | Sí | No |

GitHub, GitLab y Bitbucket están probados con cuentas reales. Si algo falla, [abre una issue](https://github.com/VictorOrts/VOTkraken/issues).

### Taller de commits

El rebase interactivo, con el resultado al lado mientras decides: reordenar, unir, reescribir mensajes, eliminar o partir un commit en dos. Avisa de los conflictos antes de empezar.

### Mensajes escritos en tu Mac

En macOS 26 o posterior, con Apple Intelligence, la app propone el mensaje del commit y explica los cambios de un commit o de una rama. Lo hace el modelo de Apple en el propio ordenador, así que tu código no sale de él.

## Instalación

Hace falta un Mac con **macOS 15 o posterior** y **Xcode 27** para compilar. Todavía no hay una versión para descargar.

```bash
git clone https://github.com/VictorOrts/VOTkraken.git
```

```bash
cd VOTkraken && scripts/instalar.sh
```

El script compila la versión Release, la copia en Aplicaciones y después borra todo lo compilado. Para instalarla en otra carpeta, dásela como argumento: `scripts/instalar.sh ~/Applications`.

Si tienes un certificado «Apple Development» en el llavero, la firma con él y macOS no vuelve a pedir permiso para el llavero en cada versión.

Si falta `git`, la app ofrece instalarlo con Homebrew o con las herramientas de Apple.

## Primeros pasos

1. Pulsa **⌘O** para abrir un repositorio, o **⇧⌘N** para clonar uno.
2. Para las pull requests y los repositorios privados, inicia sesión en **Ajustes (⌘,)**. Los servidores propios de GitHub y GitLab se añaden en la misma pantalla.
3. Para abrir repositorios desde la terminal, elige **VOTkraken → Instalar el comando votkraken…** y después:

```bash
votkraken .
```

| Atajo | Qué hace |
| --- | --- |
| ⌘1 a ⌘6 | Cambios, Grafo, Codemap, Revisión, Pull requests e Issues |
| ⌘K | Buscar acciones y ramas |
| ⌘↩ | Crear el commit |
| ⌘B | Nueva rama |
| ⇧⌘F, ⇧⌘L, ⇧⌘P | Fetch, Pull y Push |
| ⌥⌘Z, ⌥⇧⌘Z | Deshacer y rehacer la última acción de git |
| ⌘D | Abrir el archivo en Tentáculo |
| ⇧⌘D | Abrir el archivo en Tinta |
| ⌥⌘T | Abrir la terminal en el repositorio |
| ⇧⌘T | Reabrir la última pestaña cerrada |

## Privacidad y seguridad

- **Sin telemetría ni servidores propios.** La app solo se conecta a los servicios de tus remotos y a los que configures en Ajustes.
- **Los tokens se guardan en el llavero de macOS**, nunca en un archivo de preferencias.
- **Las contraseñas de git no pasan por la app.** Se usan el *credential helper* de git y el agente SSH. Si no hay ninguna para un servidor, sirve la sesión o el token que tengas en la app: también para push, pull y clonar.
- **Pregunta antes de confiar.** Un repositorio puede traer hooks y ajustes que ejecutan programas con solo abrirlo, o que dejan las credenciales al descubierto. Si los encuentra en una carpeta que no has abierto antes, los enseña y no abre nada hasta que lo decidas.
- **Nada se sobrescribe a ciegas.** El *force push* usa `--force-with-lease` y `--force-if-includes`, y una pull request solo se fusiona en el commit que has revisado.

Si encuentras un fallo de seguridad, cuéntalo en privado: los pasos están en [SECURITY.md](SECURITY.md).

## Desarrollo

Abre `VOTkraken.xcodeproj` y ejecuta el esquema `VOTkraken`. No hay que descargar ninguna dependencia. Para abrir un repositorio al arrancar, pasa los argumentos `-openRepo /ruta/al/repo`.

| Carpeta | Contenido |
| --- | --- |
| `VOTkraken/Git` | Ejecución de `git`, lectura de sus respuestas, diffs y cálculo del grafo. Sin interfaz |
| `VOTkraken/GitHub` | Clientes de GitHub, GitLab y Bitbucket, inicio de sesión y llavero |
| `VOTkraken/Codemap` | Relaciones entre archivos y diagrama |
| `VOTkraken/AI` | Mensajes y explicaciones con el modelo de Apple |
| `VOTkraken/App` | Estado de la app (`AppModel`) y de cada repositorio (`RepositoryStore`) |
| `VOTkraken/Views` | Vistas SwiftUI |
| `VOTkrakenTests` | Pruebas unitarias y de integración, con repositorios git temporales |
| `VOTkrakenUITests` | Pruebas de interfaz y accesibilidad |

Las pruebas unitarias tardan unos segundos y no tocan la red ni tus preferencias:

```bash
xcodebuild -project VOTkraken.xcodeproj -scheme VOTkraken -destination 'platform=macOS' test
```

Las de interfaz duran unos diez minutos y mueven el ratón. macOS pide permiso para automatizar la interfaz. Usan otro identificador de app, así que tampoco tocan tus preferencias:

```bash
xcodebuild -project VOTkraken.xcodeproj -scheme VOTkrakenUI -destination 'platform=macOS' test
```

### Contribuir

Los errores y las ideas van en las [issues](https://github.com/VictorOrts/VOTkraken/issues). Antes de un cambio grande, abre una para hablarlo. En una pull request:

- Si corriges un fallo, añade una prueba que falle sin el arreglo.
- Los textos se escriben en español en el código, y su traducción al inglés va en `VOTkraken/Localizable.xcstrings`.
- Los comentarios del código van en inglés y explican el porqué, no el qué.

El número de versión sale de la última etiqueta: con `v1.3`, la app dice 1.3. Lo hecho y lo pendiente está en [TAREAS.md](TAREAS.md).

Si distribuyes tu propia versión, registra tus propias aplicaciones OAuth en GitHub y GitLab y cambia los `clientID` de `VOTkraken/GitHub/ForgeLogin.swift`. Son identificadores públicos, no secretos, pero representan a esta app.

## Licencia

[MIT](LICENSE). Puedes usar, modificar y distribuir el código, siempre que conserves el aviso de copyright.

VOTkraken no está afiliado a GitKraken, GitHub, GitLab, Bitbucket ni Apple. Sus nombres pertenecen a sus dueños.
