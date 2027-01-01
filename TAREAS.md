# Tareas de VOTkraken

`[x]` hecho y con test o captura · `[~]` hecho, falta probarlo a mano · `[ ]` pendiente

## 1. Fiabilidad
- [x] Cancelar comandos en curso
- [x] Mostrar el progreso de clone, fetch, pull y push (probado a mano con el repositorio de Godot, de 88.773 commits)
- [x] Actualizar en tiempo real con FSEvents
- [x] Tests de fetch, pull, clone, rebase, cherry-pick, revert y reset
- [x] Deshacer y rehacer commits, merges, resets y cambios de rama

## 2. Conflictos
- [x] Parser de marcadores que conserve los bytes del archivo
- [x] Elegir nuestro, suyo o ambos en cada bloque
- [x] Editar a mano el resultado de un bloque
- [x] Resolver conflictos de archivo eliminado o binario
- [x] Guardar y preparar el archivo resuelto

## 3. Diff e historial
- [x] Staging por línea
- [x] Descartar un fragmento
- [x] Vista lado a lado
- [x] Resaltado de sintaxis
- [x] Historial de un archivo, siguiendo renombrados
- [x] Blame
- [x] Resaltar las palabras cambiadas
- [x] Comparar imágenes: lado a lado, deslizar y fundido

## 4. Ramas y remotos
- [x] Renombrar rama local
- [x] Eliminar rama remota
- [x] Force push con `--force-with-lease`
- [x] Enviar etiquetas
- [x] Añadir, editar y quitar remotos
- [x] Arrastrar una rama sobre otra para merge o rebase
- [x] Rebase interactivo: reordenar, reescribir mensaje, squash, fixup y drop

## 5. App
- [x] Ajustes: ruta de git, pull por defecto y fetch automático (probado a mano)
- [x] Ajustes: abrir el gitignore y la configuración globales de git (probado a mano)
- [x] Icono: un kraken con commits en los tentáculos (originales en `docs/icon`)
- [x] Reabrir las pestañas de la sesión anterior
- [x] Paleta de comandos
- [x] Localización: español e inglés, según el idioma del sistema
- [x] Tema claro, oscuro o el del sistema (probado a mano)
- [x] Medir `git log` con 50.000 commits: 137 ms; 16 ms con `git commit-graph write --reachable`
- [x] Medir la interfaz con 50.000 commits: abrir 115 ms; mover la selección 75 ms en Debug, igual con 1.500 que con 9.000 filas cargadas

## 6. Git avanzado
- [x] Submódulos: estado, descargar y actualizar
- [x] Worktrees: crear, abrir en pestaña y quitar
- [~] Git LFS: patrones, archivos y descarga (no se va a probar: no se usa, sin archivos pesados)
- [x] Git Flow
- [x] Bisect guiado
- [x] Stash con nombre
- [x] Stash parcial, por archivos

## 7. Ideas de GitKraken y GitHub
- [x] Codemap: diagrama de carpetas y archivos con flechas de dependencia, leyenda y notas; vista alternativa por tamaño
- [x] Codemap: recorridos guiados y vistas guardadas
- [x] Ocultar y aislar ramas en el grafo
- [x] Aviso de conflictos antes de fusionar con la rama principal
- [x] Revisión de una rama con comentarios por línea, archivos vistos y exportación a Markdown
- [x] Pull requests de GitHub: lista, checks, revisión y creación (probadas con dos cuentas reales)
- [x] Ver y responder los comentarios que ya tiene una pull request (probado en GitHub con una cuenta real)
- [x] Fusionar una pull request: merge, squash o rebase (probado en GitHub con una cuenta real)
- [x] Issues de GitHub: lista, creación y rama desde una issue (probado con una cuenta real)
- [x] GitLab y Bitbucket (probados con cuentas reales)
- [x] Grafo: columnas configurables y búsqueda por mensaje, autor, archivo o contenido
- [x] Pull requests apiladas (probado en GitHub con una cuenta real)

## 8. Necesitan una decisión o cuenta tuya
- [x] Iniciar sesión en GitHub desde el navegador, con renovación automática (probado con una cuenta real; la renovación, solo con test)
- [x] Iniciar sesión en GitLab desde el navegador, con renovación automática y push por HTTPS (probado con una cuenta real)
- [x] Mensajes de commit con IA, con el modelo de Apple y sin enviar nada fuera del Mac
- [ ] Revisión de código con IA, y mensajes con un modelo externo (requiere elegir proveedor y clave de API)

## 9. Mejoras encontradas al revisar el código y la app
Datos y seguridad
- [x] Guardar el mensaje de commit a medias al cerrar la app
- [x] Recuperar trabajo perdido desde el reflog
- [x] Avisar antes de deshacer un commit que ya se envió
- [x] Avisar al preparar archivos de más de 50 MB o con posibles secretos

Uso diario
- [x] Ver el contenido de un stash antes de aplicarlo, con sus archivos sin seguimiento
- [x] Buscar texto dentro del diff, ignorar espacios y elegir el contexto
- [x] Comparar dos commits o ramas cualesquiera
- [x] Cherry-pick y revert de varios commits a la vez (⌘ o ⇧ y clic)
- [x] Añadir a `.gitignore` desde el menú de un archivo
- [x] Abrir en el editor, en la terminal, en el navegador o en una herramienta de diff externa (probado a mano)
- [x] Plantilla de commit, coautores y contador de longitud del título
- [x] Identidad de git por repositorio; firma visible en el detalle del commit (en el grafo obligaría a comprobar miles)
- [x] Pull con autostash y limpieza de ramas ya fusionadas

GitHub
- [x] Buscar y paginar más allá de 100 pull requests e issues
- [x] Editar etiquetas, revisores y asignados; cerrar y reabrir issues (probado en GitHub y GitLab con cuentas reales)
- [x] Marcar hilos como resueltos (probado en GitHub con una cuenta real) y aplicar sugerencias de código (con test)
- [x] Ver los registros de los checks que fallan (probado en GitHub con una cuenta real)
- [~] GitHub Enterprise (sin probar: requiere un servidor propio)
- [x] Notificaciones de revisiones pedidas y checks terminados (probadas en GitHub con cuentas reales)

Rendimiento y calidad
- [x] No refrescar por cambios en carpetas ignoradas, como `build/` o `node_modules/`
- [x] Cargar más commits al llegar al final, sin pulsar el botón
- [x] Pedir confirmación antes de mostrar diffs de más de 20.000 líneas y recortar líneas enormes
- [x] Tests de interfaz: preparar y hacer commit, abrir pantallas en inglés, fusionar con commit de merge o squash, y aviso al salir con git en marcha
- [~] Accesibilidad: nombres en campos, menús y diagrama, y activar commits del grafo (falta repetir la auditoría y un repaso con VoiceOver)

## 10. Ideas de Fork
- [x] Ramas agrupadas en carpetas, filtro y ramas fijadas en la barra lateral
- [x] Árbol de archivos de cualquier commit y restaurar una versión
- [x] Mensajes de commit recientes
- [x] Copiar, guardar y aplicar parches (probado a mano)
- [x] Commits pendientes en los botones Pull y Push
- [x] Comandos propios (probado a mano)
- [x] Reabrir pestañas cerradas y marcar las que tienen cambios (probado a mano)
- [x] Grafo visible junto al archivo, con los detalles a la derecha o abajo
- [x] Plegar merges en el grafo
- [x] Reordenar y hacer squash arrastrando commits en el grafo
- [x] Rebase con `--update-refs` y aviso previo de conflictos en rebase y cherry-pick
- [x] Historial de un fragmento de código
- [x] Estadísticas del repositorio
- [x] Grupos de repositorios (probado a mano)

## 11. Codemap e interfaz

- [x] Relaciones reales: sin contar comentarios, textos, tipos privados ni anidados; con alias `@/` y nombres `.js` de TypeScript
- [x] Vista general por carpetas, siempre de izquierda (quien usa) a derecha (lo usado), con las dependencias circulares marcadas
- [x] A qué archivos puede afectar un cambio, y relaciones de carpetas enteras
- [x] Archivos nuevos sin `git add`, solo código, y recordar lo abierto al cambiar de pantalla
- [x] Un clic selecciona y doble clic abre la carpeta, con zoom hacia ella (probado a mano)
- [x] Barra lateral: ramas remotas dentro de su remoto y sin secciones vacías
- [x] Ajustes en pestañas y revisión sin panel vacío
- [x] ⌘1 a ⌘6 para cambiar de pantalla; buscar commits lleva al grafo
- [x] Grafo: color por autor, etiquetas unidas a su commit, fechas relativas y resumen de cambios sin commit
- [x] Ficha del commit con autor, SHA para copiar y recuento de cambios; archivos en lista o por carpetas
- [x] Título y descripción del commit en campos separados
- [x] El grafo reserva sitio para el mensaje: autor, SHA y fecha se ocultan si no caben
- [x] Coautores con su avatar en la ficha, paleta con atajos, y hojas con el fondo de la app
- [x] Rama actual en la barra superior, con cambio rápido
- [~] Aviso si falta git, con instalación por Homebrew o con las herramientas de Apple (probado con un Homebrew simulado)

## 12. Robustez y rendimiento

- [x] Ejecutar git sin bloquear hilos: moverse rápido por el grafo ya no cuelga la app
- [x] Cancelar la lectura del commit o del archivo que ya no está en pantalla
- [x] Preparar y quitar miles de archivos a la vez (antes la app se cerraba)
- [x] No esperar a los programas que un hook deja en segundo plano
- [x] Diffs de más de 40 MB: se avisa en vez de cargarlos en memoria
- [x] La actualización automática no vuelve a leer los commits si las ramas no han cambiado
- [x] Codemap y búsqueda de claves en paralelo
- [x] Notas, recorridos y revisiones ilegibles se guardan aparte en vez de sobrescribirse
- [x] Aviso al salir con una operación de git en marcha
- [x] Repositorios enormes, medido con Godot (88.773 commits y 14.498 archivos): abrir, actualizar, el codemap y buscar por autor, archivo o contenido tardan entre 4 y 34 veces menos
- [x] Diagrama del codemap: colores y curvas se calculan una vez y no con cada movimiento del ratón (probado a mano)
- [x] Las búsquedas encuentran también los commits de un HEAD suelto, y la de archivos ya no se llena de merges
- [x] Progreso de git en el idioma de la app y sin cortar al clonar (probado a mano)

## 13. Uso diario

- [x] Una fusión con conflictos abre la pantalla para resolverlos, en vez de un error
- [x] Aviso al preparar un archivo que aún tiene marcas de conflicto
- [x] Acciones del rebase interactivo explicadas en español
- [x] Tras fusionar una pull request: volver a la rama base, actualizarla y eliminar la rama local
- [x] Instalador que deja la app en Aplicaciones y borra la versión anterior y lo compilado
- [x] Idioma de la app (español o inglés) desde Ajustes, sin depender del idioma del Mac
- [x] App instalada firmada con el certificado de desarrollo
- [x] Limpiar ramas: reconoce las fusionadas con squash o rebase
- [x] Abrir repositorios desde Finder, el Dock y la terminal (`votkraken .`)
- [x] Añadir lo preparado a un commit antiguo; si choca con los posteriores, todo queda como estaba
- [x] Cherry-pick sin crear el commit, exportar como `.zip` y eliminar etiquetas también del remoto
- [x] Publicar un repositorio en GitHub o GitLab y clonar desde la lista de los tuyos (probado en los dos con una cuenta real)
- [x] Al clonar, repositorios de GitHub, GitLab y Bitbucket con filtro por cuenta (probado en los tres con cuentas reales)
- [x] La sesión de GitHub de la app sirve también para push, pull y clonar (probado con una cuenta real)
- [x] La versión de la app sale de la última etiqueta
- [x] Explicar un commit o una rama con el modelo de Apple, sin enviar nada fuera del Mac
- [x] Clonar solo la historia reciente, los archivos a demanda o algunas carpetas, y cambiarlo después
- [x] `RepositoryStore` repartido en archivos por temas
- [x] Quitar una fila mientras se edita (comandos, servidores, recorridos) ya no cierra la app
- [x] Tras fusionar en un solo commit, el panel muestra siempre los cambios preparados
- [x] Notas de la versión a partir de los commits entre dos etiquetas
- [x] Cambiar entre abiertas y todas es inmediato, y las issues llegan de 25 en 25 al bajar
- [x] Inicializar una carpeta con README, `.gitignore`, licencia y primer commit
- [x] Tentáculo, el comparador propio, dentro de la ventana: archivo entero a dos lados, curvas entre cambios, código movido, mapa y colores por tipo
- [x] Copiar cambios de un lado a otro desde el comparador, con opción de deshacer
- [x] Combinar las dos versiones eligiendo bloque a bloque, con el resultado a la vista antes de guardar
- [x] Comentarios y textos de varias líneas con su color en diffs, autoría y Tentáculo
- [x] Tentáculo: buscar en las dos versiones y escribir a mano en el resultado
- [x] Tentáculo: comparar dos archivos cualesquiera
- [x] Tentáculo: resolver los conflictos de una fusión cara a cara
- [x] Leer y escribir comentarios en las issues
- [x] Tentáculo: ver la versión original de cada conflicto
- [x] Comentar una revisión o una pull request desde Tentáculo
- [x] Comparar dos carpetas, ramas o etiquetas como un árbol
- [x] Tinta: recorrer la vida de un archivo con una línea del tiempo, coloreado por autor o antigüedad
- [x] Taller de commits: ver cómo quedará la rama, aviso de conflictos antes de empezar y partir un commit en dos

## 14. Revisión completa antes de publicar

- [x] Checks en directo en las pull requests: cuántos faltan, paso actual, tiempo y repetir los que fallan (probado con una pull request real; repetir un check, solo con respuestas simuladas)
- [x] Fusionar una pull request cuando pasen sus checks; se detiene si uno falla, hay conflictos o llegan commits nuevos (fusión probada con una pull request real; las paradas, solo con respuestas simuladas)
- [x] Preguntar también ante ajustes de git que dejan las credenciales al descubierto o que cargan otros archivos
- [x] Push y force push solo de la rama actual, y nunca a una rama con otro nombre sin que git esté configurado para ello
- [x] Deshacer comprueba dónde está la rama de verdad, por si se hizo un commit desde la terminal
- [x] Ramas y etiquetas con el mismo nombre ya no se confunden
- [x] Una pull request ya fusionada se puede revisar entera
- [x] README en español e inglés, con capturas, y política de seguridad
- [x] Licencia MIT
- [x] Repositorio público, con `main` protegida contra borrado y force push, y avisos privados de seguridad activados
- [x] Versión 1.6 etiquetada y subida a GitHub
- [x] Código de Tentáculo comentado en español, con una explicación general al principio de `ComparisonView.swift`
- [x] Ventana de inicio: rama, cambios y última apertura de cada repositorio, buscador, atajos y arrastrar una carpeta (probado a mano)
- [x] Rediseño de Ajustes: explicaciones a la vista, cuentas por servicio, solo las apps de comparar que hay en el Mac y deshacer al quitar un comando (revisado a mano)
- [x] Ajustes: aviso cuando macOS bloquea las notificaciones y botón para elegir el ejecutable de git (probados a mano)

## 15. Mejoras de uso diario

- [x] Lo que se descarta, se restaura o se pierde en un reset hard queda 30 días en Recuperar trabajo, para compararlo o recuperarlo
- [x] Commits por recibir y enviar en la ventana de inicio, y «Actualizar todo» por grupo
- [x] Etiquetas con mensaje, que puede salir de las notas de la versión
- [x] Cerrar y reabrir pull requests; en Bitbucket, rechazarlas (con respuestas simuladas)
- [~] Push, pull y clonar en Bitbucket y en servidores propios con el token de la app (con test; falta una cuenta real)
- [x] Recordar cómo se resolvió un conflicto (rerere), revisar el resultado y volver a resolverlo
- [x] Autoría sin los commits de formato de `.git-blame-ignore-revs`, con cualquier versión de git
- [x] Recuperar stashes eliminados durante 30 días
- [x] Omitir un commit en un cherry-pick, una reversión o un rebase, y aviso cuando se queda vacío
- [x] Revertir una fusión, con la explicación de lo que implica
- [x] Preguntar antes de perder un resultado escrito a mano, en los conflictos y en Tentáculo
- [x] Archivos y mensajes con finales de línea de Windows
- [x] La rama principal es la que diga el servidor, no solo `main`, `master` o `develop`
- [x] Revisión completa del código: fallos corregidos en filtros, pestañas, mapa, notas y estadísticas
