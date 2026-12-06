# Loomaion

Grabador de pantalla tipo Loom para Mac. Vive en la barra de menús, graba tu pantalla con tu cara en una burbuja, te deja recortar el vídeo y lo sube a Google Drive copiando el enlace.

## Qué hace

- **Barra de menús**: icono arriba a la derecha, sin icono en el Dock. Mientras grabas muestra el tiempo.
- **Escenas**: *Pantalla + cámara* (burbuja redonda que puedes arrastrar, como Loom) o *Solo pantalla*.
- **Audio**: tu micrófono + el sonido del Mac (los dos se pueden activar o desactivar).
- **Controles al grabar**: cuenta atrás de 3 s, barra flotante con terminar, pausar y borrar (la barra **no** sale en el vídeo).
- **Atajos globales**: `⌥⌘R` empieza o termina la grabación, `⌥⌘P` pausa o reanuda.
- **Editor básico**: recortar el inicio, recortar el final y quitar trozos del medio, con deshacer.
- **Google Drive**: sube el vídeo a la carpeta «Loomaion» de tu Drive y copia el enlace al portapapeles.
- Los vídeos también se guardan en `~/Movies/Loomaion` (Películas › Loomaion).

Requisitos: Mac con chip Apple (M1 o posterior) y macOS 15 Sequoia o posterior.

## Instalación (y actualizaciones)

Abre **Terminal** (pulsa ⌘ Espacio y escribe «Terminal»), pega esto y pulsa Intro:

```bash
curl -fsSL https://github.com/Pedromadii/loomaion/releases/download/app-latest/install.sh | bash
```

Este comando descarga la app, la instala en Aplicaciones y la abre. macOS no la bloquea. Usa el mismo comando para actualizar.

Al abrirla, elige si quieres guardar los vídeos **en tu Mac** o **en Google Drive**. Al grabar por primera vez, acepta los permisos de **Grabación de pantalla**, **Cámara** y **Micrófono**. Si macOS te pide reabrir la app tras el permiso de pantalla, hazlo.

<details><summary>Instalación manual con el .dmg</summary>

Descarga [Loomaion.dmg](https://github.com/Pedromadii/loomaion/releases/download/app-latest/Loomaion.dmg) y arrastra la app a Aplicaciones. Como no está firmada por Apple, macOS la bloqueará. Ve a **Ajustes del Sistema → Privacidad y seguridad → Abrir igualmente**.
</details>

**Para cerrarla del todo**: icono ⏺ → **Salir**. Cerrar una ventana solo la oculta, porque la app sigue viviendo en la barra de menús.

## Conectar Google Drive

Necesitas el archivo de credenciales `client_secret_….json` que se descarga en Google Cloud Console, en *Clientes OAuth → App de escritorio → Descargar JSON*.

1. Déjalo en tu carpeta **Descargas**.
2. En Loomaion → Ajustes, pulsa **Conectar con Google**. Si estás en el editor, también vale **Subir a Google Drive**.
3. La app encuentra el archivo sola, abre el navegador para iniciar sesión y queda conectada para siempre. Si el archivo no está en Descargas, te pide que lo elijas.

Si Google muestra un error al iniciar sesión:
- **«Acceso bloqueado»** o **«no ha completado el proceso de verificación»**: en Google Cloud → Pantalla de consentimiento → **Público**, pulsa **Publicar app**, o añade tu email como usuario de prueba.
- **«Google no ha verificado esta aplicación»**: pulsa **Configuración avanzada → Ir a Loomaion**. Es tu propia app y solo accede a los archivos que ella misma crea en tu Drive.
- **Error de la API de Drive al subir**: [activa la Google Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com) en tu proyecto.

> El archivo de credenciales no está incluido en el repositorio porque es público.

## Uso

1. Pulsa el icono ⏺ de la barra de menús.
2. Elige la escena, la cámara y el micrófono. Con **Ver cámara** puedes colocar la burbuja antes de empezar (arrástrala; con clic derecho cambias el tamaño).
3. **Empezar grabación** (o `⌥⌘R`). Tras la cuenta atrás, todo lo que haya en esa pantalla queda grabado.
4. Para terminar, pulsa ⏹ en la barra flotante, `⌥⌘R` o el icono de la barra de menús.
5. Se abre el editor:
   - Mueve la línea blanca por la línea de tiempo.
   - **Recortar inicio hasta aquí** y **Recortar final desde aquí** quitan los extremos.
   - Para quitar un trozo del medio: **Inicio del corte**, mueve la línea, **Fin del corte** y **Quitar trozo**.
   - Pon un título y pulsa **Subir a Google Drive**. Al terminar, el enlace queda copiado.

## Para desarrolladores

App nativa en Swift (SwiftUI + AppKit) que usa ScreenCaptureKit, AVFoundation y la API REST de Google Drive.

- La compila GitHub Actions en un Mac (`.github/workflows/build.yml`) con cada push y la publica en la release `app-latest`.
- Para compilarla en local: `./scripts/build-app.sh` (necesita Xcode 16 o posterior). El resultado queda en `dist/`.
