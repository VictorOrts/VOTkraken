# Tareas de VOTkraken

`[x]` hecho y con test o captura · `[~]` hecho, falta probarlo a mano · `[ ]` pendiente

## 1. Fiabilidad
- [x] Cancelar comandos en curso
- [~] Mostrar el progreso de clone, fetch, pull y push
- [x] Actualizar en tiempo real con FSEvents
- [x] Tests de fetch, pull, clone, rebase, cherry-pick, revert y reset
- [x] Deshacer y rehacer commits, merges, resets y cambios de rama

## 2. Conflictos
- [x] Parser de marcadores que conserve los bytes del archivo
- [~] Elegir nuestro, suyo o ambos en cada bloque
- [~] Editar a mano el resultado de un bloque
- [x] Resolver conflictos de archivo eliminado o binario
- [x] Guardar y preparar el archivo resuelto

## 3. Diff e historial
- [x] Staging por línea
- [x] Descartar un fragmento
- [x] Vista lado a lado
- [x] Resaltado de sintaxis
- [x] Historial de un archivo, siguiendo renombrados
- [x] Blame

## 4. Ramas y remotos
- [x] Renombrar rama local
- [x] Eliminar rama remota
- [x] Force push con `--force-with-lease`
- [x] Enviar etiquetas
- [x] Añadir, editar y quitar remotos
- [~] Arrastrar una rama sobre otra para merge o rebase
- [x] Rebase interactivo: reordenar, reescribir mensaje, squash, fixup y drop

## 5. App
- [~] Ajustes: ruta de git, pull por defecto y fetch automático
- [~] Icono
- [~] Reabrir las pestañas de la sesión anterior
- [~] Paleta de comandos
- [ ] Localización a otros idiomas
- [ ] Tema claro
- [x] Medir `git log` con 50.000 commits: 137 ms; 16 ms con `git commit-graph write --reachable`
- [ ] Medir la interfaz con repositorios grandes

## 6. Git avanzado
- [ ] Submódulos
- [ ] Worktrees
- [ ] Git LFS
- [ ] Git Flow
- [ ] Bisect
- [x] Stash con nombre
- [ ] Stash parcial

## 7. Ideas de GitKraken y GitHub
- [x] Codemap: diagrama de carpetas y archivos con flechas de dependencia, leyenda y notas; vista alternativa por tamaño
- [ ] Codemap: recorridos guiados y vistas guardadas
- [x] Ocultar y aislar ramas en el grafo
- [x] Aviso de conflictos antes de fusionar con la rama principal
- [x] Revisión de una rama con comentarios por línea, archivos vistos y exportación a Markdown
- [~] Pull requests de GitHub: lista, checks, revisión y creación (probado con respuestas simuladas)
- [ ] Ver y responder los comentarios que ya tiene una pull request
- [ ] Fusionar una pull request
- [ ] Issues de GitHub
- [ ] GitLab y Bitbucket
- [ ] Columnas configurables y filtro por autor en el grafo
- [ ] Pull requests apiladas

## 8. Necesitan una decisión o cuenta tuya
- [ ] Iniciar sesión en GitHub desde el navegador (requiere registrar una app OAuth; hoy se usa un token)
- [ ] Revisión y mensajes de commit con IA (requiere elegir proveedor y clave de API)
- [ ] Firma con Developer ID y notarización (requiere cuenta de Apple Developer)
- [ ] Actualizaciones automáticas (requiere un sitio donde publicar versiones)
