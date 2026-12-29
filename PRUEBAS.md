# Pruebas con cuentas reales

Guion para cerrar las tareas `[~]` de [TAREAS.md](TAREAS.md) que dependen de GitHub, GitLab y Bitbucket.

- **V**: lo hace Victor. Crear cuentas, iniciar sesión, escribir tokens y contraseñas, aceptar condiciones y permisos del llavero.
- **C**: lo hace Claude, con el navegador integrado y git.
- **App**: los clics en VOTkraken los da V. Claude solo tiene permiso para ver su ventana: dice qué pulsar y comprueba el resultado.
- Cada resultado se comprueba también en la web del servicio, no solo en la app.
- Resultado: `OK`, `FALLO` (con el error exacto) o `NO PROBADO` (con el motivo).

Ningún token ni contraseña se escribe en el chat, en este archivo ni en un comando.

## 0. Preparación

### Cuentas (V)

| Id | Servicio | Dónde se inicia sesión | Necesaria |
| --- | --- | --- | --- |
| GH-A | GitHub, la tuya | App | Sí |
| GH-B | GitHub, la segunda | Navegador integrado | Sí |
| GL-A | GitLab | App y navegador integrado | Sí |
| GL-B | GitLab, la segunda | Navegador integrado (cerrando antes la sesión de GL-A) | Solo para GL-12 y GL-13 |
| BB-A | Bitbucket, con un workspace | App (token) y navegador integrado | Sí |
| BB-B | Bitbucket, la segunda | Navegador integrado (cerrando antes la sesión de BB-A) | Solo para BB-09 |

GitHub permite una cuenta personal gratuita y, además, una «machine account», pensada para tareas automáticas. Si GH-B no encaja ahí, sirve la cuenta de otra persona que quiera ayudar.

Con GH-A la app actúa en nombre de tu cuenta real. Solo se toca el repositorio de prueba.

### Token de Bitbucket (V)

Crea un token de API de Bitbucket con caducidad corta y estos permisos:

- `read:user:bitbucket`
- `read:workspace:bitbucket`
- `read:repository:bitbucket` y `write:repository:bitbucket`
- `read:pullrequest:bitbucket` y `write:pullrequest:bitbucket`

En **Ajustes (⌘,)**, escríbelo como `correo:token`.

La app no presta esta sesión a git: `GitCredentialHelper` solo cubre github.com y gitlab.com. Para push y clone, git pedirá la contraseña una vez en la terminal. El usuario es `x-bitbucket-api-token-auth` y la contraseña, el token.

### Comprobaciones previas (C)

- [ ] La app instalada corresponde al último commit. Si no, V ejecuta `scripts/instalar.sh`.
- [ ] En Ajustes, los tres servicios muestran la cuenta esperada.
- [ ] No hay credenciales propias de git para gitlab.com. Si las hay, git las usa antes que las de la app y GL-02 y GL-14 no prueban nada. Esta orden solo muestra si existen, sin la contraseña:

```bash
security find-internet-password -s gitlab.com
```

Si aparece una, V decide si la retira durante la prueba. Claude no la borra.

### Repositorio de prueba (C)

Una carpeta local nueva, `votkraken-pruebas`, con `main` y un `notas.txt` de unas 20 líneas. Se publica **privada** en cada servicio, con una copia local por servicio. Nunca se usa un repositorio real.

## 1. GitHub

Cierra las líneas 64, 100 y 104 de TAREAS.md.

Antes: C publica el repositorio desde la app y V confirma la invitación a GH-B como colaborador. GH-B la acepta en el navegador.

| Id | Pasos | Esperado | Resultado |
| --- | --- | --- | --- |
| GH-01 | App: en una pull request de GH-A, **Editar > Revisores** y marcar GH-B | GH-B aparece como revisor en la web | OK (2026-12-29): en la #1 |
| GH-02 | App: desmarcar GH-B | Desaparece en la web | OK (2026-12-29) |
| GH-03 | Ajustes > Avisos: **Cada 5 min**, con el repositorio abierto. Esperar un ciclo completo. Después, GH-B crea una pull request en la web y pide revisión a GH-A | Llega «Te piden una revisión en…» en unos 5 min | OK (2026-12-29): revisión pedida a las 13:30:25 y aviso antes de las 13:33 |
| GH-04 | Pulsar el aviso | Se abre esa pull request en la app | OK (2026-12-29) |
| GH-05 | Esperar otro ciclo | El aviso no se repite | OK (2026-12-29): aviso a las 13:42:39 y ninguno en la consulta de las 13:47:41, con la revisión aún pendiente |
| GH-06 | App: en la pull request de GH-B, comentario en una línea, resumen y **Pedir cambios** | La web muestra «Changes requested» y el comentario en su línea | OK (2026-12-29): en la #2, con el comentario en la línea 2 |
| GH-07 | GH-B sube un commit. App: **Cargar los commits nuevos** y **Aprobar** | La web muestra la aprobación de GH-A | OK (2026-12-29): `segundo-commit.txt` cargado y la #2 aprobada |
| GH-08 | App: intentar aprobar una pull request propia de GH-A | GitHub lo rechaza y la app explica el motivo | OK (2026-12-29): «GitHub respondió 422: Unprocessable Entity: Review Can not approve your own pull request» |

En GH-08, la app enseñaba el motivo de GitHub tal cual, en inglés. Corregido con test: ahora lo explica en su idioma.

La primera consulta de avisos solo toma nota de lo que ya había. Por eso GH-03 necesita un ciclo antes de pedir la revisión.

## 2. GitLab

Cierra las líneas 74 y 172, y la parte de GitLab de las líneas 68 y 173.

GL-A es la cuenta de la app y GL-B, la cuenta de prueba, que está en el navegador integrado. V invita a GL-B como Developer del proyecto, y con ella se comprueban en la web todos los resultados.

| Id | Pasos | Esperado | Resultado |
| --- | --- | --- | --- |
| GL-01 | App: **Publicar en GitHub o GitLab…**, GitLab, privado | Proyecto creado y privado, con `main` subida y seguimiento configurado | OK (2026-12-29): `main` sigue a `origin/main`; otra cuenta recibe un 404 |
| GL-02 | App: commit y push con remoto HTTPS | El commit está en la web, sin pedir contraseña | OK (2026-12-29): cuatro ramas nuevas subidas por HTTPS, sin credencial propia de git |
| GL-03 | App: clonar desde la lista de repositorios propios, con el filtro por cuenta | El proyecto aparece como privado y se clona | OK (2026-12-29): con candado, el filtro enseña solo los de GitLab, y clonado por HTTPS con `main` y sus ramas remotas |
| GL-04 | App: crear una merge request normal y otra como **Borrador** | Las dos en la web; la segunda, con «Draft:» | OK (2026-12-29): cuatro normales y la !6 como borrador, con «Draft:» y descripción |
| GL-05 | App: comentario general | Aparece en la web | OK (2026-12-29): en la !5 |
| GL-06 | App: revisión con comentarios en una línea añadida, una eliminada y una sin cambios | Cada uno en su línea exacta | OK (2026-12-29): añadida (15), eliminada (10) y sin cambios (12 → 11) |
| GL-07 | App: responder a un hilo, resolverlo y reabrirlo | La web refleja los tres pasos | OK (2026-12-29) |
| GL-08 | App: fusionar con merge | Fusionada; la app ofrece limpiar la rama local | OK (2026-12-29): !2 fusionada, `main` actualizada y rama local eliminada |
| GL-09 | App: fusionar otra con squash | Fusionada en un solo commit | OK (2026-12-29): los dos commits de la !4 quedan en uno, más el commit de merge del proyecto |
| GL-10 | App: crear una issue, comentarla, cambiar etiquetas y asignado, quitar el asignado, cerrarla y reabrirla | La web refleja cada cambio. Las etiquetas se crean antes en la web | OK (2026-12-29): comprobado en el historial de la issue #1 |
| GL-11 | Crear en la web un conflicto entre dos ramas y abrir la merge request en la app | La app avisa del conflicto y no deja fusionar | OK (2026-12-29): «Hay conflictos con la rama base» y **Fusionar…** desactivado |
| GL-12 | App: poner a GL-B como revisor y quitarlo | La web lo refleja | OK (2026-12-29): puesto y quitado en la !2 |
| GL-13 | GL-B crea una merge request. App: **Aprobar** | La web muestra la aprobación de GL-A | OK (2026-12-29): la aprobación consta en la !7. Al repetirla, GitLab la rechaza, la app lo explica y el resumen no se envía |
| GL-14 | Con la sesión iniciada en el navegador (no con un token), dejar pasar más de dos horas y hacer push como primera acción | Funciona sin volver a iniciar sesión | OK (2026-12-29): sesión de las 11:07 renovada a las 13:02 y push a las 13:19, sin credencial propia de git |
| GL-15 | Justo después, cargar las merge requests | Se cargan sin error 401 | OK (2026-12-29) |
| GL-16 | Opcional: `.gitlab-ci.yml` con un trabajo que falla. App: **Ver registro** y **Repetir** | Registro sin códigos de color; el trabajo vuelve a empezar | OK (2026-12-29), tras corregirlo: antes no salían **Repetir**, **Ver registro** ni **Abrir**. El trabajo se repite y el registro sale limpio |

- La app no ofrece «Pedir cambios» ni rebase en GitLab. No es un fallo.
- Hallazgo en GL-08: al limpiar, la app dice «En GitLab la rama no se toca», pero GitLab la borró al fusionar (`force_remove_source_branch`, activado por defecto en el proyecto). Corregido: el aviso dice que el servicio puede borrarla.
- Causa de GL-16, ya corregida: en `GitLabClient.checks`, el trabajo se reconocía por `target_url`, y GitLab lo envía como `null` en los trabajos propios. Además, el registro trae ahora una marca de tiempo al principio de cada línea (`2026-12-29T11:05:42.838590Z 01O `) que la app no quitaba.
- En GL-14, la app renovó la sesión en segundo plano, poco antes de que caducara, y no en el propio push. El push llama a la misma función de renovación, pero ese orden exacto solo está probado con test.
- Hallazgo en GL-13: si la aprobación se rechazaba por repetida, el resumen de la revisión no llegaba a enviarse. Corregido con test.
- GL-16 depende de que la cuenta pueda usar los runners de GitLab, que quizá pidan verificar la identidad. Si lo piden, queda `NO PROBADO`.

## 3. Bitbucket

Cierra la parte de Bitbucket de las líneas 68 y 173.

Antes: C crea en la web un repositorio privado vacío, porque la app no publica en Bitbucket. V hace el primer push desde la terminal para guardar la credencial de git. Antes de BB-09, V confirma la invitación a BB-B con permiso de escritura.

| Id | Pasos | Esperado | Resultado |
| --- | --- | --- | --- |
| BB-01 | Ajustes: comprobar la cuenta | Muestra el usuario de BB-A | OK (2026-12-29): «Conectado como ortsto» |
| BB-02 | App: clonar desde la lista, con el filtro por cuenta | El repositorio aparece como privado y se clona | OK (2026-12-29): con candado, el filtro enseña solo los de Bitbucket, y clonado |
| BB-03 | App: crear una pull request normal y otra como **Borrador** | Las dos en la web, con su estado | OK (2026-12-29): #6 normal y #7 en borrador |
| BB-04 | App: comentario general y respuesta | Aparecen en la web, la respuesta en su hilo | OK (2026-12-29): en la #6. La app solo ofrece responder a los comentarios de línea, no a los generales |
| BB-05 | App: revisión con comentarios en una línea añadida y otra eliminada | Cada uno en su línea y lado | OK (2026-12-29): eliminada (10) y añadida (15) |
| BB-06 | App: resolver un hilo y reabrirlo | La web refleja los dos pasos | OK (2026-12-29) |
| BB-07 | App: fusionar tres pull requests, con merge, squash y rebase | La historia corresponde a cada método | OK (2026-12-29): #1 con squash, #2 con merge y #3 con rebase |
| BB-08 | Abrir una pull request en la app, subir otro commit desde la web y fusionar sin recargar | La app se niega: «la rama tiene commits nuevos» | OK (2026-12-29): «Bitbucket no permite hacerlo ahora: la rama tiene commits nuevos», y la #4 sigue abierta |
| BB-09 | BB-B crea una pull request. App: **Pedir cambios** y después **Aprobar** | La web muestra cada veredicto de BB-A | OK (2026-12-29): en la #1 |
| BB-10 | Dos ramas apiladas, y una pull request con descripción de la de arriba hacia `main`. App: **Pila… > Crear y ordenar las pull requests** | Se crea la de abajo, la base de la de arriba cambia y se conservan el título y la descripción | OK (2026-12-29): creada la #8; la #5 apunta a `pila-abajo` y conserva título y descripción |

- En BB-10, la app envía el título y la base, pero no la descripción. Bitbucket la conserva.
- La app no ofrece issues, etiquetas, revisores ni registros en Bitbucket. No es un fallo.

## 4. Cierre

1. C rellena los resultados y actualiza TAREAS.md y la nota de los README. Solo pasa a `[x]` lo que tenga todas sus pruebas en `OK`.
2. Cada `FALLO` se corrige con un test que lo reproduzca y se repite la prueba.
3. C enseña la lista exacta de repositorios de prueba. Se borran solo si V lo confirma: no se pueden recuperar con garantías.
4. V revoca el token de Bitbucket, cierra las sesiones de prueba y restaura las suyas en la app. También retira del llavero la credencial de git de bitbucket.org.
5. V vuelve a poner los avisos como estaban.

## Fuera de este guion

GitHub Enterprise (necesita un servidor), Git LFS (falta `git lfs`), notarización, IA externa y las pruebas locales a mano.
