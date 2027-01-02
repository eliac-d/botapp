<div align="center">

# Kirito-Bot-MD para Android

**Tu propio bot de WhatsApp, ejecutándose en tu teléfono**

Sin Termux, sin comandos de instalación y sin pagar un servidor.

<a href="https://github.com/eliac-d/botapp/releases"><img src="https://img.shields.io/badge/DESCARGAS-APK-16a34a?style=for-the-badge&logo=android&logoColor=white" alt="Descargas"></a>
<a href="https://whatsapp.com/channel/0029VbC195k9xVJWUtGQ2m29"><img src="https://img.shields.io/badge/CANAL-WhatsApp-25d366?style=for-the-badge&logo=whatsapp&logoColor=white" alt="Canal de WhatsApp"></a>

[Instalación](#instalación) · [Permisos](#permisos) · [Antes de usarla](#antes-de-usarla) · [Desarrolladores](#para-desarrolladores)

</div>

> [!NOTE]
> La aplicación está en fase de pruebas. El APK se publicará en la sección de descargas cuando esté listo. Puede aparecer con el nombre **dix-bot** en algunas pantallas: es la app para **Kirito-Bot-MD**.

---

## Qué hace

| Sección | Para qué sirve |
|:--|:--|
| **Inicio** | Instalar, actualizar, iniciar y detener el bot |
| **Consola** | Ver la actividad, responder al bot y reiniciarlo |
| **Archivos** | Ver, crear, editar y eliminar archivos del bot |
| **Ajustes** | Revisar los permisos de notificación y batería |

## Requisitos

- Android 7.0 o superior, de 64 bits (arm64).
- Espacio libre y conexión a internet.
- Una cuenta en [DixHub.one](https://dixhub.one/login) para obtener tu clave.
- Un número de WhatsApp. Se recomienda que no sea tu número personal.

## Instalación

1. Descarga el APK desde [Descargas](https://github.com/eliac-d/botapp/releases).
2. Ábrelo y permite la instalación desde tu navegador si Android lo pide.
3. Abre la app y concede los permisos.
4. Toca **Instalar programa** y espera a que termine.
5. Toca **Iniciar bot**.
6. En la **Consola**, escribe los datos que pida el bot, como tu clave de DixHub y tu número con código de país.
7. Cuando aparezca el código de vinculación, abre WhatsApp y entra a **Dispositivos vinculados → Vincular un dispositivo → Vincular con número de teléfono**.

Cuando el estado muestre **En línea**, tu bot está funcionando. Escribe `#menu` en WhatsApp.

## Permisos

| Permiso | Para qué se usa |
|:--|:--|
| **Notificaciones** | Muestra un aviso fijo con el estado del bot y botones para reiniciar o detener |
| **Ignorar optimización de batería** | Ayuda a que Android no cierre el bot al apagar la pantalla |
| **Internet** | Descargar el programa y conectarse a WhatsApp y a la API |
| **Servicio en primer plano** | Mantener el bot activo aunque salgas de la app |
| **Mantener activo el procesador** | Evitar que el bot se pause mientras está encendido |

La app no solicita acceso a tus contactos, cámara, micrófono, ubicación, SMS ni a tus archivos personales.

### Si el bot se detiene en segundo plano

Android puede cerrar aplicaciones para ahorrar energía. Para evitarlo:

1. Entra a **Ajustes → Aplicaciones → Kiriti-Bot-MD → Batería**.
2. Elige **Sin restricciones**.
3. En marcas como Xiaomi, Huawei, Oppo o Vivo, activa también el **inicio automático** si aparece.

Los nombres de los menús cambian según el teléfono.

## Antes de usarla

- **El bot corre en tu teléfono.** Su velocidad depende del equipo, del espacio libre y de tu internet. Con una conexión lenta puede responder tarde o desconectarse.
- **Consume batería y datos**, porque permanece activo.
- **Si desinstalas la app o borras sus datos**, perderás la sesión y los datos del bot.
- **Protege tu clave y tu sesión.** No compartas capturas de la consola con tu clave o código de vinculación.
- Kirito-Bot-MD no está afiliado a Meta ni a WhatsApp. Usa el bot sin spam; WhatsApp puede restringir números que incumplan sus términos.

## API de DixHub

Las búsquedas y descargas multimedia usan la API de [DixHub.one](https://dixhub.one), por lo que necesitas tu propia clave.

- Tiene un límite gratuito, suficiente para uso personal normal.
- Ofrece planes de pago si tu bot necesita más capacidad.
- DixHub.one es un servicio independiente, con sus propios límites y condiciones. Esta app no incluye uso gratuito ilimitado de su API.

---

## Para desarrolladores

### Cómo funciona

```mermaid
flowchart TD
    A[App Flutter] --> B[Consulta latest.json en Kirito-Bot-MD]
    B --> C[Descarga el paquete con Node.js y el bot]
    C --> D[Verifica SHA-256 y descomprime]
    D --> E[Servicio de Android ejecuta Node.js]
    E --> F[WhatsApp]
    E --> G[API de DixHub]
```

El APK es el panel de control. El bot y Node.js se descargan aparte desde los lanzamientos de [Kirito-Bot-MD](https://github.com/eliac-d/Kirito-Bot-MD), así se puede actualizar el bot sin reinstalar la app.

Un servicio en primer plano ejecuta el bot y lo reinicia si se cierra. La sesión y la base de datos se guardan fuera de la carpeta del programa para conservarlas al actualizar.

### Estructura

| Archivo | Función |
|:--|:--|
| `lib/main.dart` | Pantallas, instalación y actualizaciones |
| `lib/console.dart` | Consola |
| `lib/file_explorer.dart` | Explorador de archivos |
| `.../kiritibot/MainActivity.kt` | Comunicación entre Flutter y Android |
| `.../kiritibot/BotForegroundService.kt` | Ejecución del bot en segundo plano |
| `.github/workflows/build-apk.yml` | Compilación y firma del APK |

### Crear tu propio APK con GitHub Actions

**1.** Haz un *fork* de este repositorio.

**2.** Crea tu llave de firma y conviértela a texto:

```bash
keytool -genkeypair -v -keystore upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
base64 -w 0 upload-keystore.jks
```

**3.** En tu repositorio entra a **Settings → Secrets and variables → Actions** y crea:

| Secreto | Valor |
|:--|:--|
| `KEYSTORE_BASE64` | El texto generado en el paso anterior |
| `KEYSTORE_PASSWORD` | Contraseña de la llave |
| `KEY_ALIAS` | `upload` |
| `KEY_PASSWORD` | Contraseña del alias |

**4.** Entra a **Actions → Build Kirito-Bot-MD APK → Run workflow**. Escribe un tag, por ejemplo `v1.0.0`, para publicar el APK en tus lanzamientos.

Guarda tu archivo `.jks` y no lo subas al repositorio. Si lo pierdes, los usuarios tendrán que desinstalar la app para instalar una versión nueva.

### Compilar en tu computadora

Necesitas Flutter 3.24.5, Java 17 y el SDK de Android.

```bash
git clone https://github.com/eliac-d/botapp.git
cd botapp
flutter create --platforms=android --org com.dixbot --project-name dix_bot .
git checkout -- android lib pubspec.yaml
rm -rf android/app/src/main/kotlin/com/dixbot/dix_bot android/app/build.gradle.kts
```

Copia tu llave a `android/app/upload-keystore.jks` y crea `android/key.properties`:

```properties
storePassword=TU_CONTRASEÑA
keyPassword=TU_CONTRASEÑA
keyAlias=upload
storeFile=upload-keystore.jks
```

Compila:

```bash
flutter pub get
flutter build apk --release --target-platform android-arm64
```

El APK queda en `build/app/outputs/flutter-apk/app-release.apk`.

### Personalizar tu versión

| Qué cambiar | Dónde |
|:--|:--|
| Origen del bot | `kManifestUrl` en `lib/main.dart` |
| Canal y soporte | `kChannelUrl` y `kSupportUrl` en `lib/main.dart` |
| Color principal | `kAccent` en `lib/main.dart` |
| Nombre de la app | `android:label` en `AndroidManifest.xml` |
| Identificador | `applicationId` en `android/app/build.gradle` y la verificación en el workflow |

Si usas tu propio bot, tu lanzamiento debe incluir un `latest.json` con los campos `tag`, `version`, `url`, `sha256`, `entry` y `nodeBinary`.

---

<div align="center">

<table>
<tr>
<td align="center" width="240">
<a href="https://github.com/eliac-d"><img src="https://github.com/eliac-d.png" width="72" alt="eliac-d"></a><br>
<sub>CREADOR</sub><br>
<a href="https://github.com/eliac-d"><b>eliac-d</b></a>
</td>
</tr>
</table>

[Soporte en WhatsApp](https://wa.me/50432955554)

</div>
