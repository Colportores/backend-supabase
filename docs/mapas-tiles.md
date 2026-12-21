# Mapas propios (tiles) — HU-SYNC-010 / HU-UBI-003, lado servidor

La app y el panel dibujan el mapa con **archivos PMTiles de OpenStreetMap que viven en un bucket público
de Supabase Storage**, un solo estilo MapLibre compartido y un catálogo que dice qué hay. Sin proveedor
de mapas aparte, sin claves de API y sin login para leer. Decisión de Cristian del 06/10
([comentario en backend-supabase#42](https://github.com/Colportores/backend-supabase/issues/42#issuecomment-6018730476)).

Esta guía cubre las dos etapas de backend-supabase#42:

- **Etapa 1**: bucket, CORS y Range, estilo, glyphs y sprites, catálogo y la primera ciudad (Montevideo).
- **Etapa 2**: **las ciudades salen de `public.ciudad`** (cada una guarda su rectángulo; el publicador publica las que
  lo tienen, sin ninguna lista en el repo) y **los paquetes de las zonas** se publican **fuera del catálogo público**,
  cada uno con su enlace en `public.zona.paquete_mapa` ([§ Mapas de las zonas](#mapas-de-las-zonas)).

Departamento y Uruguay (backend-supabase#68): **la lista fija de departamentos, de Uruguay y de sus
ciudades sale de OpenStreetMap** y vive en el repo ([§ El catálogo de Uruguay](#el-catálogo-de-uruguay-departamentos-y-ciudades-de-openstreetmap),
backend-supabase#139); el publicador ya corta los dos niveles con esos rectángulos, a pedido (`--solo departamentos|uruguay`).
El proyecto sigue en el plan Free (decisión de Cristian del 30/11, «Límite Pro»): el tope por archivo es de 50 MB para
todos los niveles, **cada departamento sale en un archivo** y **todo Uruguay sale partido en archivos de 50 MB**, que la
app baja y junta ([§ Tamaño](#tamaño-tope-por-archivo-partes-y-siempre-zoom-15)). El bucket a 2 GiB y Uruguay en un solo
archivo, para cuando se pase a Pro, son de backend-supabase#328.

## Qué hay en el bucket

Bucket `mapas`: **público y de solo lectura**. Cualquiera lee `…/storage/v1/object/public/mapas/<ruta>` sin
login; solo `service_role` escribe (ver [§ Seguridad](#seguridad)).

```
mapas/
├── catalogo.json                         ← qué paquetes hay; lo escribe el publicador, siempre último
├── estilo/
│   ├── colportores.json                  ← EL estilo MapLibre (app y panel)
│   ├── glyphs/NotoSans-Regular/0-255.pbf …   ← tipografías
│   └── sprites/grayscale{,@2x}.{json,png}    ← íconos
├── paquetes/
│   ├── ciudad/montevideo.<sha12>.pmtiles       ← una ciudad entera
│   ├── ciudad/<slug>.parte1de2.<sha12>.pmtiles ← si no entra en 50 MB: dos o más archivos
│   ├── departamento/<slug>.<sha12>.pmtiles     ← un departamento, siempre un archivo (tope 50 MB)
│   └── uruguay/uruguay.parte1de4.<sha12>.pmtiles ← todo Uruguay, partido en archivos de hasta 50 MB
└── zonas/
    └── <32 caracteres al azar>.pmtiles         ← el mapa de UNA zona; NO está en el catálogo
```

El nombre de un paquete de ciudad lleva los primeros 12 caracteres de su SHA-256: **un archivo publicado nunca se pisa**
(el de una zona es un nombre al azar, nuevo en cada versión: lo mismo).
Un mapa nuevo es un archivo nuevo, y el catálogo —que se sube al final— pasa a apuntarle. El archivo viejo
no se borra enseguida: queda en el bucket **7 días contados desde que el catálogo dejó de nombrarlo**
([§ Qué se borra y cuándo](#qué-se-borra-y-cuándo)). Por eso un teléfono que estaba bajando el mapa viejo, o que
retoma una descarga pausada con `Range`, termina bien; y por eso los paquetes se sirven con
`Cache-Control: public, max-age=31536000, immutable`.

## Cómo se consume (contrato para la app y el panel)

1. **Leer el catálogo**: `GET <SUPABASE_URL>/storage/v1/object/public/mapas/catalogo.json`. Todas las rutas
   que trae (`estilo.url`, `partes[].archivo`) son **relativas a la URL del catálogo**. El campo `retirados` es
   del publicador (cuenta los 7 días de gracia): la app y el panel lo ignoran.
2. **Elegir el paquete de la ciudad por `ambito_id`**: es el id de la ciudad en `public.ciudad`, el mismo que la
   app ya tiene en su réplica local (`nivel: "ciudad"`). **Siempre viene**: el publicador lo lee de la fila de la
   ciudad (el paquete existe porque la ciudad tiene su rectángulo cargado). `id` (`ciudad-montevideo`, su nombre
   sin tildes y con guiones) es solo el identificador del paquete dentro del catálogo.
3. **Descargar** cada `partes[].archivo` y comprobar `tamano_bytes` y `sha256`. La descarga se puede reanudar con
   `Range`. Cada parte pesa como mucho 50 MB (el tope del plan Free, para todos los niveles). Un departamento es siempre
   una parte; una ciudad grande y todo Uruguay vienen en varias.
4. **El estilo** es uno solo: `estilo/colportores.json`. Su fuente de tiles viene con un valor a completar:
   `sources.protomaps.url = "pmtiles://REEMPLAZAR"`. El cliente lo cambia por el archivo del paquete que
   tiene (`pmtiles://<URL o ruta local del .pmtiles>`). Glyphs y sprites ya vienen con URL absoluta del bucket
   (`glyphs` y `sprite` del estilo), que es lo que necesita el panel.
   Un paquete **de varias partes** necesita una fuente por parte, con las capas repetidas apuntando a cada una
   (MapLibre no une dos archivos en una fuente).
   **La app, para el mapa sin conexión ([front-colportores-mobile#286](https://github.com/Colportores/front-colportores-mobile/issues/286)),
   tiene que reemplazar también `glyphs` y `sprite`** por copias que viajen dentro de la app, igual que
   `sources.protomaps.url`: si los deja, MapLibre los pide al bucket y, sin red, no dibuja rótulos ni íconos aunque
   el mapa esté bajado. Lo que hay que copiar: `estilo/glyphs/<fuente>/<rango>.pbf` (NotoSans-Regular, -Medium e
   -Italic; los rangos `0-255`, `256-511` y `8192-8447`) y `estilo/sprites/grayscale{,@2x}.{json,png}`; están en
   `assets/` de [lib-mapa](https://github.com/Colportores/lib-mapa) (con sus licencias, ADR-019) y son los mismos que
   se publican. `glyphs` queda como
   `<local>/glyphs/{fontstack}/{range}.pbf` y `sprite` como `<local>/sprites/grayscale`.
   **Por eso la URL absoluta del estilo publicado no es un error** (revisado en backend-supabase#259 contra ADR-011 y
   ADR-019): es la que necesita el panel, que lee el estilo del bucket con conexión. La app no usa ese estilo: el suyo
   viaja con ella (decisión de Cristian del 21/10, «Estilo mapa», ADR-011) y reemplaza `glyphs` y `sprite` por los que
   lleva adentro (`file://<local>/…`, `estilo_mapa.dart` de front-colportores-mobile), que con lib-mapa salen del
   paquete de la librería (ADR-019).
5. **¿Hay mapa nuevo?** Comparar el `version` del paquete con el que se bajó: es el SHA-256 de la parte (o,
   con varias, el de sus SHA-256 en orden). Es lo que usa `hayActualizacion`.
   **El estilo se compara igual**: `estilo.version` es el SHA-256 de `estilo/colportores.json`. Si es distinto del
   que la app guardó, vuelve a pedir el estilo (~240 KB); si es igual, no lo pide. Cambia cuando se publica una
   release nueva de lib-mapa (`publicar --solo estilo`, que sube el estilo **y el catálogo**).
   **Quien baje el estilo compara el SHA-256 de lo que bajó con `estilo.version`**, como con los paquetes: el CDN
   puede servir `estilo/colportores.json` hasta 60 s con la copia vieja (`max-age=60`) justo después de que el
   catálogo ya trae la versión nueva. Si no coinciden, se queda con su copia y reintenta más tarde; si no, guardaría
   el estilo viejo con la versión nueva y no lo volvería a pedir hasta el próximo cambio.
6. **Atribución visible**: «© OpenStreetMap» (ODbL). Viene en `sources.protomaps.attribution` y en `fuente` del catálogo.
7. **El mapa de la zona del colportor** no está en el catálogo: el enlace viene **con la zona**, en su columna
   `paquete_mapa`, por el sync (el pull serializa todas las columnas de `zona`; el contrato lo documenta un PR de
   docs aparte, [§ Qué falta](#qué-falta)). Se descarga `<SUPABASE_URL>/storage/v1/object/public/mapas/<archivo>`,
   se comprueba `tamano_bytes` y `sha256`, y se reanuda con `Range`, como un paquete de ciudad. Un mapa nuevo es un
   `sha256` distinto. `anteriores` es del publicador (cuenta los 7 días de gracia): la app lo ignora. Si
   `paquete_mapa` es `null` (todavía no se publicó, o la zona ya no está activa), la zona se ve con el paquete de su
   ciudad. [§ Mapas de las zonas](#mapas-de-las-zonas).

El panel (navegador) lee lo mismo directo del bucket: por eso el CORS ([§ CORS y Range](#cors-y-range)).

## El catálogo

```json
{
  "version": 1,
  "generado_en": "2026-10-06T15:32:09Z",
  "fuente": { "proveedor": "Protomaps (datos de OpenStreetMap)", "atribucion": "© OpenStreetMap contributors", "licencia": "ODbL 1.0" },
  "estilo": { "url": "estilo/colportores.json", "fuente_de_tiles": "protomaps",
              "version": "3b5d5c3712955042212316173ccf37be800e3d2f4c0e1e6c4b2d7a9f8e1c0a64" },
  "paquetes": [
    {
      "id": "ciudad-montevideo",
      "nivel": "ciudad",
      "ambito_id": "0199a3f0-7c1e-7a4b-9d3e-5f2b8c6a1d40",
      "nombre": "Montevideo",
      "bbox": [-56.433, -34.945, -55.948, -34.701],
      "zoom_min": 0,
      "zoom_max": 15,
      "tamano_bytes": 10920234,
      "version": "581c301248397e2f6ad764adeb4c13f45a564bf129587731e1629e1c9935022a",
      "partes": [
        { "archivo": "paquetes/ciudad/montevideo.581c30124839.pmtiles", "tamano_bytes": 10920234,
          "sha256": "581c301248397e2f6ad764adeb4c13f45a564bf129587731e1629e1c9935022a",
          "bbox": [-56.433, -34.945, -55.948, -34.701] }
      ],
      "fuente_build": "20261006",
      "actualizado_en": "2026-10-06T15:31:41Z"
    }
  ],
  "retirados": [
    { "archivo": "paquetes/ciudad/montevideo.0a1b2c3d4e5f.pmtiles", "desde": "2026-10-06T15:32:09Z" }
  ]
}
```

| campo | qué es |
|---|---|
| `version` (raíz) | versión del **formato** del catálogo (hoy 1); un cambio incompatible la sube |
| `generado_en` | cuándo se publicó el catálogo (ISO 8601, UTC) |
| `estilo.version` | SHA-256 del `estilo/colportores.json` publicado; si cambia, la app vuelve a pedir el estilo |
| `paquetes[].nivel` | `ciudad` < `departamento` < `uruguay` (como `NivelCobertura` de la app). **`zona` no va**: el validador lo rechaza ([§ Privacidad](#privacidad)) |
| `paquetes[].ambito_id` | la ciudad: su id en `public.ciudad`; el departamento: su nombre normalizado ([§ El catálogo de Uruguay](#el-catálogo-de-uruguay-departamentos-y-ciudades-de-openstreetmap)). **Obligatorio en las ciudades y en los departamentos** (la app elige el paquete por él y descarta un departamento sin él). **El de todo Uruguay no lo lleva** (cubre cualquier lugar) y hay uno solo; `validar` lo exige |
| `paquetes[].zoom_min/zoom_max` | zooms que trae el archivo; más allá, MapLibre amplía el último |
| `paquetes[].tamano_bytes` | suma de las partes |
| `paquetes[].version` | qué cambió: SHA-256 de la parte única, o de los SHA-256 de las partes unidos con `\n` |
| `paquetes[].partes[]` | `archivo` (relativo al catálogo), `tamano_bytes`, `sha256` y, en ciudades, su `bbox` |
| `fuente_build` | build de Protomaps del que se cortó (`AAAAMMDD`) |
| `actualizado_en` | cuándo se cortó ese paquete |
| `retirados[]` | **solo para el publicador.** Archivos que el catálogo dejó de nombrar y todavía no se borraron: `archivo` y `desde` (cuándo salieron). De ahí se cuentan los 7 días de gracia. La app y el panel lo ignoran |

Lo valida `tiles/src/catalogo.mjs` (`validar`) antes de subirlo: versión, ids únicos, rutas relativas, tamaños,
SHA-256, que `version` coincida con las partes, que el estilo traiga su `estilo.version` (un SHA-256), que cada
ciudad traiga su `ambito_id` y que un archivo no esté a la vez en un paquete y en `retirados`. Un catálogo inválido
no se publica.

El publicador **lee el catálogo anterior y pregunta si un paquete ya está por la API autenticada del Storage**
(`/storage/v1/object/authenticated/…`, con la clave de servicio), no por la URL pública. Esa API también puede
contestar con la copia que el CDN guardó hasta 60 s (el catálogo se sirve con `max-age=60`), aunque se pida con
`no-cache`: dos `publicar --ciudad` seguidos perdían la ciudad de la primera corrida (backend-supabase#271). Por eso
el catálogo leído **solo vale si su eTag es el que da el listado del bucket** (`POST /storage/v1/object/list`, que va
a la base y no pasa por el CDN); si no coinciden, el publicador espera 15 s y vuelve a leer, y si en 75 s no consigue
la copia vigente **falla sin subir nada** («esperá un par de minutos y volvé a correr»): nunca fusiona sobre un
catálogo viejo. Sin clave (`--dry-run`) lee por la URL pública, sin esa comprobación (un simulacro no escribe).

### Privacidad

El catálogo y el bucket son públicos, y el archivo `.pmtiles` de una zona lleva **su rectángulo en el encabezado y
en los tiles**: quien lo baje ve dónde trabaja ese equipo. Decisión de Cristian del 06/10 («Zona pública»):

- **los paquetes de zona no están en el catálogo** (`validar` rechaza uno), y sus archivos viven bajo `zonas/` con
  un nombre de **128 bits al azar** que no deriva del id de la zona ni de su contenido;
- el bucket **no se puede listar** sin la clave de servicio (no hay ninguna política sobre `storage.objects`), así
  que el nombre no figura en ningún lado público;
- el enlace está en `public.zona.paquete_mapa`, y le llega **solo al colportor que ve esa zona** (la política de
  lectura de `zona` y el sync);
- el publicador **no imprime ese nombre** en ningún mensaje, **tampoco en un error** de Storage o de la red (la consola
  de GitHub Actions queda como la de cualquier otra corrida): `tapar`, en `tiles/src/storage.mjs`, lo reemplaza por
  `zonas/<paquete de zona>` en todo lo que el cliente dice de una URL o de lo que contestó el servidor, y el CLI lo
  vuelve a tapar en su log y en el error final. Lo vigilan `storage.test.mjs` y `zonas.test.mjs` (HEAD y POST caídos, o
  un cuerpo de error que lo repite).

Lo que esto da es «no adivinable y sin listado», no un secreto fuerte: quien tenga el enlace lo baja, y el enlace
está en el teléfono de cada colportor de la zona. Las ciudades no tienen el problema: son públicas.

## El estilo

**El estilo sale de la librería [`lib-mapa`](https://github.com/Colportores/lib-mapa)** ([ADR-019](https://github.com/Colportores/docs-organizacion/blob/main/docs/decisiones/ADR-019-libreria-del-mapa-compartida-lib-mapa.md),
backend-supabase#256): ahí viven el estilo MapLibre, la paleta del canvas, los ajustes (los números de puerta), las
letras (glyphs Noto Sans) y los íconos (sprites), con sus tests (MapLibre válido, contraste AA, capturas a z16-z18) y
sus licencias. Backend **no arma ni pinta nada**: el publicador depende de la librería por npm, con el tag de la release
fijado en [`tiles/package.json`](../tiles/package.json) (`github:Colportores/lib-mapa#vX.Y.Z`, decisión de Cristian del
09/11, «Usar lib-mapa»: por versión del repo), y **republica en el bucket el estilo, los glyphs y los sprites de esa
release**. El recorte, el catálogo, el bucket, los secretos y el workflow «Mapas» se quedan acá: la clave de servicio no
sale de este repo.

- `node src/cli.mjs estilo` (o `publicar`) toma `armarEstilo` de la librería ([`tiles/src/lib-mapa.mjs`](../tiles/src/lib-mapa.mjs))
  y solo le pasa la URL pública del bucket: es el mismo `colportores.json` de la release de lib-mapa, con
  `<SUPABASE_URL>/storage/v1/object/public/mapas/estilo` donde la release dice `https://REEMPLAZAR/estilo`. Es
  determinista: la misma release y la misma URL dan el mismo archivo, byte por byte.
- Los glyphs y los sprites se suben desde `node_modules/@colportores/lib-mapa/assets/` a `estilo/glyphs/` y
  `estilo/sprites/`. La versión de la librería queda en el estilo (`metadata["colportores:estilo"]`) y en el log del
  publicador.
- Las URL de glyphs y sprites tienen que ser absolutas (MapLibre no las resuelve contra la del estilo), así que el
  estilo se genera **por proyecto**, con la URL pública de su bucket.
- **Números de puerta de OpenStreetMap** (`address_label`): desde el zoom 16 de MapLibre, el zoom de calle del móvil,
  letra 11, halo 1,5 y el color AA de los rótulos `#5B6B82` (decisión P4 del 05/11, lib-mapa#3). Las capas propias de la
  app y del panel van por encima: donde chocan con un cuadrado numerado de la casa, gana el cuadrado.
- Los rótulos que se leen van en `#5B6B82` (4,97:1 sobre su halo, AA; decisión del 06/10) y el estilo no dibuja los
  puntos de interés. El detalle de la paleta y sus tests está en lib-mapa (`estilo/README.md`).

**Cambiar el aspecto del mapa** es una release nueva de lib-mapa y, acá, un PR que sube el tag en `tiles/package.json` y
`tiles/package-lock.json` (`npm install` en Docker) y, después del merge, `publicar --solo estilo` en cada proyecto
([§ Publicar](#publicar)). `tiles/test/lib-mapa.test.mjs` falla si el tag fijado y la versión instalada no coinciden, si
el estilo no apunta al bucket o si falta un glyph o un sprite que el estilo pide. Los assets y sus licencias:
`NOTICE.md` y `assets/NOTICE.md` de lib-mapa.

## Tamaño: tope por archivo, partes y siempre zoom 15

**Tope por archivo: 50 MB para todos los niveles** (el del plan Free). Decisión de Cristian del 30/11, «Límite Pro»
(backend-supabase#68): «Sigue gratis: partir Uruguay». Cambia el «un archivo, hasta 2 GB» de «Tope Pro» (23/10) solo para
todo Uruguay:

| Nivel | Tope por archivo | Partes |
|---|---|---|
| zona | 50 000 000 bytes | **una**: se corta por su polígono; si no entra, falla ([§ Mapas de las zonas](#mapas-de-las-zonas)) |
| ciudad | 50 000 000 bytes | una o más (la política de abajo) |
| departamento | 50 000 000 bytes | **una**: cada departamento sale en un archivo (pesan de 5,2 a 16 MB); si uno no entrara, el publicador se detiene sin subir nada, no lo parte |
| todo Uruguay | 50 000 000 bytes | **varias**: 191 MB partidos en archivos de hasta 50 MB (hoy, cuatro) |

El tope (`MAX_BYTES_POR_NIVEL`) y si un nivel se parte (`SE_PARTE_POR_NIVEL`) están en `tiles/src/politica.mjs`; `validar`
del catálogo los vuelve a mirar antes de subirlo (una parte de más de 50 MB, o un departamento de dos partes, no pasan). El
bucket sigue con su `file_size_limit` de **50 MiB** (migración 0029, `config.toml` y `bucket.mjs`, que
`tiles/test/bucket.test.mjs` obliga a coincidir).

**Para cuando se pase a Pro** (backend-supabase#328, no se hace ahora): subir el bucket a 2 GiB con una migración nueva
(y el límite de archivo del proyecto en su panel, a 2 GiB o más, **antes** de aplicarla: Storage rechaza con 413 un bucket
con tope mayor al del proyecto), y en `politica.mjs` el tope de departamento y Uruguay a 2 GB y Uruguay sin partir. El
formato del catálogo no cambia: un paquete con una sola parte ya es lo que la app lee hoy para una ciudad.

**Siempre zoom 15** (decisión de Cristian del 09/11, «Zoom 14»: «Siempre 15, partir en dos»; ADR-011 y ADR-019): los
números de puerta de OSM solo vienen en las teselas de zoom 15 (0 en zoom 14, medido el 05/11), así que **nunca se baja
el zoom máximo**. La política (`planificar`):

1. Cortar a zoom 15. Si pesa como mucho el tope de su nivel, listo: un archivo. Si no entra y el nivel no se parte
   (departamento), el publicador **se detiene** sin subir nada.
2. Si no, y el nivel se parte (ciudad, todo Uruguay), **partir en dos** por la mitad del lado más largo (en metros), y cada mitad que todavía no entre se vuelve a
   partir: dos o más archivos, todos a zoom 15, que juntos cubren el rectángulo sin huecos. La app los baja y los junta
   (una fuente de MapLibre por parte, front-colportores-mobile#189).
3. Si después de 6 cortes (64 archivos) una parte sigue sin entrar, el publicador **se detiene** con un error y no sube
   nada: es un seguro contra un recorte que no achica; ninguna ciudad real llega ahí.

Una zona no se parte ni baja de zoom: si no entra en 50 MB a zoom 15, falla ([§ Mapas de las zonas](#mapas-de-las-zonas)).

Medido el 06/10 con el build `20261006` de Protomaps: **Montevideo pesa 10,9 MB a zoom 15**, en un solo archivo.

### Cuánto pesan departamento y Uruguay (medido el 30/11)

Con `pmtiles extract --dry-run --maxzoom=15` sobre el build `20261129` de Protomaps y los rectángulos de
`tiles/datos/uruguay-osm.json` (go-pmtiles 1.31.2, el mismo corte que hace el publicador, sin bajar el archivo):

| Paquete | Peso a zoom 15 |
|---|---|
| **Todo Uruguay** | **191 MB** |
| Canelones, Lavalleja, Tacuarembó | 16 MB |
| Cerro Largo, Paysandú, Rivera, Salto | 14 MB |
| Florida | 13 MB |
| Río Negro | 12 MB |
| Durazno, Maldonado | 11 MB |
| Artigas, Montevideo, Rocha | 10 MB |
| Colonia | 8,8 MB |
| Soriano | 8,6 MB |
| Treinta y Tres | 8,0 MB |
| San José | 5,6 MB |
| Flores | 5,2 MB |

Lo que dice: **todos los departamentos entran en un archivo de menos de 50 MB**, incluso con el plan Free, y todo
Uruguay pesa 191 MB: con el plan Free sale en partes de hasta 50 MB (las estimaciones de ADR-011, de 100 a 300 MB por
departamento y de 500 MB a 1 GB el país, eran altas). El rectángulo de un departamento trae también lo que cae dentro de
él de los vecinos.

**Transferencia** (*egress*), para cuando se pase a Pro (#328): el plan Pro trae 250 GB por mes incluidos. Con estos pesos entran unas **1300 descargas
de todo Uruguay** por mes (250 GB / 191 MB), o unas **15 000 de un departamento** (250 GB / 16 MB, el más pesado). Una
campaña con decenas de colportores que bajan una vez el mapa de su departamento o del país queda muy por debajo: no es
un riesgo de costo hoy. Un build nuevo no se publica solo (cada re-corte le hace bajar el mapa otra vez a quien lo tiene).

Cada descarga de Montevideo son 10,9 MB: conviene mirar en el panel de Supabase el límite mensual de salida
(*egress*) del plan antes de que el piloto tenga muchos teléfonos bajando el mapa.

## El margen del corte de una ciudad

`pmtiles extract --bbox` copia solo las teselas que tocan el rectángulo. Con el rectángulo de la ciudad a secas, fuera de
él no hay nada: el mapa termina en una **línea recta**, y esa línea **salta en cada zoom entero** (en zoom bajo la tesela
es grande y trae algo de alrededor; en zoom alto, solo el rectángulo). Se veía en las 340 ciudades de la demo (222 tienen
un lado de menos de 2 km, así que ya en el zoom inicial 13 el contenido era un cuadrado flotante) y las zonas que se pasan
del rectángulo quedaban cortadas (diagnóstico del 30/11).

`tiles/src/margen.mjs` (`ampliarBbox`) arregla la causa antes de cortar, solo para el nivel **ciudad** (departamento y
Uruguay son enormes y no lo necesitan; las zonas se cortan por su polígono):

1. el rectángulo se **alinea a la grilla de teselas z12** (~8-10 km de lado): en todo zoom ≥ 12 el área cubierta es
   exactamente la misma, así que el borde ya no se mueve al acercar;
2. y suma **1 tesela z12 alrededor** (`MARGEN_TESELAS`): al menos ~8 km de contexto (rutas, pueblos vecinos) por lado. Con el
   zoom inicial 13 del panel (~16 km de ancho) el borde queda fuera de la pantalla; se vuelve a ver al alejar por debajo del
   zoom 12 (poner un `minZoom` en el cliente es otro trabajo). Una ciudad chica pasa a un cuadrado de 3×3 teselas (~25 km).

El **paquete del catálogo sigue diciendo el rectángulo de la ciudad** (`paquetes[].bbox` = el de `public.ciudad`);
`partes[].bbox` es el rectángulo que de verdad se cortó (el ampliado), y es también el `bounds` del encabezado del `.pmtiles`.

Por qué z12 + 1 y no z13 + 1 o z12 sin margen, medido con el build `20261130` (MB a zoom 15):

| ciudad | sin margen | z12 sin margen | z13 + 1 | **z12 + 1** |
|---|---|---|---|---|
| Libertador San Martín | 0,67 | 0,75 | 0,88 | **1,57** |
| Achar (1,2 × 1,3 km) | 0,36 | 0,39 | 0,42 | **0,76** |
| Isidoro Noblía | 0,37 | 0,40 | 0,66 | **0,90** |
| Ciudad de la Costa | 1,71 | 2,29 | 3,77 | **6,40** |
| Montevideo | 10,95 | 11,63 | 11,99 | **12,78** |

z12 sin margen deja la ciudad a ras del borde, y z13 + 1 deja el borde justo en el límite de la pantalla del zoom inicial y
recién se estabiliza desde z13. z12 + 1 cuesta ~0,4-4,7 MB más por ciudad (lo más es Ciudad de la Costa, que ahora cubre
parte de Montevideo) y ninguna se acerca a los 50 MB. Cambiar el margen es cambiar `ZOOM_GRILLA` y `MARGEN_TESELAS` y
**volver a publicar**: el `version` de cada paquete cambia y cada teléfono baja su mapa de nuevo.

## CORS y Range

PMTiles lee por rangos de bytes (`Range`), también desde el navegador. Se espera que el CORS lo ponga el gateway
de la API de Supabase para todo lo que sale de `/storage/v1` (sin configuración en el proyecto) y que el Storage
atienda `Range` con `206` y `Content-Range`. **Eso no está confirmado contra el proyecto real** (no hay credenciales
en este repo): lo confirma `verificar` después de la primera publicación ([§ Verificar](#verificar)):

- el catálogo, el estilo, los glyphs y los sprites se leen sin login;
- cada paquete: `HEAD` con el tamaño del catálogo, `Range` con `206` y el `Content-Range` correcto, y que empiece
  con la firma `PMTiles`;
- `Access-Control-Allow-Origin` para `http://localhost:3000` y `https://colportores.github.io`, y el *preflight*
  (`OPTIONS`) que manda el navegador cuando el pedido lleva `Range` e `If-Match`, como hace pmtiles.js.

Lo que sí se probó contra un Storage de verdad (`storage-api` v1.61.10, [§ Probar contra un Storage real](#probar-contra-un-storage-real)):
`Range` con `206` y `Accept-Ranges: bytes`, los `Cache-Control` de cada tipo de archivo tal como se publican, la
lectura sin login, la lectura autenticada del publicador y que `anon` y `authenticated` no escriben ni borran. Ese Storage suelto no contesta CORS ni el preflight (de eso se ocupa el
gateway), así que la prueba pone delante un gateway mínimo que imita el plugin `cors` de Kong; lo que contesta el
proyecto real lo dice `verificar`. Si el CORS del proyecto no alcanzara, es un pendiente para Cristian: el gateway es
de Supabase y no se resuelve desde este repo.

## Seguridad

- El bucket es público para **leer**; no hay ninguna política sobre `storage.objects` para él, así que `anon` y
  `authenticated` no pueden subir, pisar, borrar ni listar. Solo `service_role` escribe, y lo prueban
  `supabase/tests/0036_bucket_mapas_test.sql` y `tiles/prueba-storage/acceso-anonimo.mjs`.
- La clave de servicio **no está en el repo**. Sale de los secretos del environment de GitHub ([§ Publicar](#publicar)).
  Tampoco sale por la consola: `publicar` y `verificar` pasan todo lo que imprimen por `ocultar`
  (`tiles/src/secretos.mjs`), también el cuerpo de un error HTTP (un servidor o un proxy puede devolver los
  encabezados que recibió, con el `Authorization`). Lo vigila `tiles/test/secretos.test.mjs`, con un servidor que
  hace justamente eso.
- Borrar: el Storage trae un trigger (`protect_objects_delete`) que rechaza con `42501` todo `DELETE` directo a
  `storage.objects`, salvo el que hace la propia API de Storage. Una política `for delete` demasiado abierta solo
  sería explotable por la API; aun así pgTAP 0036 activa `storage.allow_delete_query` para que el test vigile las
  políticas y no dependa de ese trigger.
- Lo único sensible es dónde trabaja cada equipo, y por eso los mapas de las zonas van fuera del catálogo, con
  nombre al azar y sin listado ([§ Privacidad](#privacidad)): lo vigilan `tiles/test/zonas.test.mjs` (el nombre no sale
  en el log), `tiles/test/catalogo.test.mjs` (el catálogo rechaza una zona) y `tiles/prueba-storage/zona-publicada.mjs`
  (la clave anónima no lista `zonas/` ni sube a esa carpeta). Todo lo demás es público: un mapa de OpenStreetMap, una
  paleta y los ids de las ciudades.
- El bucket solo acepta `application/json`, `application/octet-stream`, `application/x-protobuf`, `image/png`
  y `text/plain`, y archivos de hasta 50 MiB (migración 0029; el de 2 GiB con Pro es de backend-supabase#328).

## Publicar

El código está en [`tiles/`](../tiles) (Node 22; la única dependencia es lib-mapa, por tag de GitHub, que trae
`@protomaps/basemaps`; `npm ci` la baja de GitHub sin credenciales, porque el repo es público). Usa el CLI de Protomaps
[`go-pmtiles`](https://github.com/protomaps/go-pmtiles) **1.31.2** (se baja solo, con SHA-256 verificado), que lee por
`Range` solo la zona pedida de `https://build.protomaps.com/AAAAMMDD.pmtiles` (el planeta entero pesa ~138 GB: no se
descarga).

**Qué se publica lo dice la base, no el repo.** Cada ciudad guarda su rectángulo en `public.ciudad`
(`bbox_oeste`, `bbox_sur`, `bbox_este`, `bbox_norte`, migración 0031; se carga como dice
[`guia-carga-manual.md` § 2](guia-carga-manual.md#2-ciudad)) y el publicador publica **las ciudades que lo tienen**. Una
ciudad sin rectángulo no tiene mapa propio: el publicador la lista («ciudades sin rectángulo …») y sigue; las 11 que OSM
no delimita llevan un cuadrado aproximado de 4 x 4 km y se publican como las demás
([abajo](#las-ciudades-sin-área-en-osm-un-cuadrado-aproximado-de-4-x-4-km)). Cada zona
se corta por su polígono (`public.zona.poligono_geojson`).

```
node src/cli.mjs estilo     [--url-base URL] [--salida DIR]      # solo escribe el estilo en un archivo
node src/cli.mjs publicar   [--solo estilo|ciudades|zonas|departamentos|uruguay] [--ciudad SLUG] [--zona ID]
                            [--pais ISO] [--regenerar] [--quitar ID] [--build AAAAMMDD] [--dry-run]
node src/cli.mjs verificar  [--url URL]
node src/cli.mjs catalogo-uruguay [--salida ARCHIVO] [--funcion-sql ARCHIVO] [--overpass URL]
```

`publicar` (sin `--solo`: todo), en este orden, para que el catálogo **nunca apunte a algo que todavía no está**:
1. lee de `public.ciudad` (PostgREST, con la clave de servicio) las ciudades **del país** con rectángulo (`UY` si no
   se pasa `--pais`, [§ Otro país: `--pais`](#otro-país---pais)). **Dos ciudades del mismo nombre en distintos
   departamentos se publican las dos** (el catálogo de OSM trae diez nombres así: «La Paz» en Canelones y en Colonia,
   «Las Piedras» en Artigas y en Canelones…): a esas, y solo a esas, el paquete les suma el departamento
   (`ciudad-la-paz-canelones`, `ciudad-la-paz-colonia`); las demás conservan `ciudad-<nombre>`, así que un paquete ya
   publicado no cambia de nombre. Si una ciudad publicada como `ciudad-la-paz` gana una homónima con rectángulo, pasa a
   `ciudad-la-paz-canelones` como en un renombre (el archivo viejo se retira con su gracia) (backend-supabase#259). Si
   aun así dos dan el mismo nombre de paquete (mismo nombre **en el mismo departamento**: casi seguro una repetida, se
   da de baja la sobrante), si a una de las homónimas le falta el departamento (se carga con
   [`guia-carga-manual.md` § 2](guia-carga-manual.md#2-ciudad)) o si una tiene un nombre sin letras, **se detiene antes
   de subir nada** y dice cuáles y qué hacer;
2. crea o ajusta el bucket `mapas` (público, 50 MiB, tipos permitidos);
3. sube el estilo, glyphs y sprites;
4. corta cada ciudad **con margen** ([§ El margen del corte](#el-margen-del-corte-de-una-ciudad)) según la política de tamaño y sube sus partes **solo si ese SHA-256 todavía no está**;
5. valida y sube el catálogo, **último**; los archivos que el catálogo nuevo ya no nombra quedan anotados en
   `retirados`, con la fecha de esta corrida;
6. borra los archivos retirados hace más de **7 días** ([§ Qué se borra y cuándo](#qué-se-borra-y-cuándo));
7. **las zonas**, después de las ciudades ([§ Mapas de las zonas](#mapas-de-las-zonas)): una zona con falla no deshace
   lo ya publicado y la corrida termina con error al final.

Repetir `publicar` con los mismos datos no sube nada nuevo («sin cambios»). Si los mapas no cambiaron pero sí
el nombre de la ciudad, su rectángulo o su `ambito_id`, el paquete conserva sus archivos y su `version` y el catálogo
se actualiza («datos del catálogo actualizados»). Si una ciudad **cambia de nombre**, su paquete nuevo reemplaza al
viejo en el catálogo (el mismo `ambito_id` no puede estar en dos) y el archivo viejo se retira con su gracia. Una
ciudad ya publicada que **perdió su rectángulo o se dio de baja se conserva** y el publicador avisa («aviso: … sigue
en el catálogo, pero …»): retirar un mapa a los teléfonos es una decisión de producto, no un efecto de editar una fila.
**El aviso dice qué hacer.** Si fue a propósito, `publicar --solo ciudades --quitar ciudad-<slug>` (se puede repetir)
saca ese paquete del catálogo y deja sus archivos en `retirados`, con la gracia de 7 días
([§ Qué se borra y cuándo](#qué-se-borra-y-cuándo)); si no, se vuelve a cargar su rectángulo o se la da de alta
([guía de carga manual § 2](guia-carga-manual.md#2-ciudad)). `--quitar` se rechaza, **sin subir nada**, si el catálogo no
tiene ese paquete de ciudad, si esa ciudad **se sigue publicando** (está viva y con rectángulo: primero hay que darla de
baja o sacarle el rectángulo), si va con `--ciudad` o si va con `--solo estilo|zonas`; lo que se quita a propósito deja
de avisarse.
`--dry-run` hace todo menos escribir; sin clave de servicio no puede leer la base, lo avisa y no simula ciudades ni zonas.

`--ciudad <slug>` publica solo esa ciudad (el slug es su nombre en minúsculas, sin tildes y con guiones: `montevideo`,
`san-jose`; con una homónima en otro departamento, también el departamento: `la-paz-colonia`); si ninguna ciudad con rectángulo coincide, se detiene sin subir nada. `--solo estilo` sube el estilo **y
también el catálogo**, con la `estilo.version` nueva y los paquetes como estaban: así los teléfonos se enteran de que el
estilo cambió. `--solo ciudades` exige que el catálogo ya tenga `estilo.version` (o sea, que el estilo ya se haya
publicado). `--solo zonas` solo hace lo de las zonas.

#### Otro país: `--pais`

El dominio es Uruguay: sin `--pais`, `publicar` toma las ciudades de `UY`, como siempre. Para publicar las de otro país
(`public.ciudad` → `pais.iso_code`) se pasa su código **ISO 3166-1 alpha-2**:

```
node src/cli.mjs publicar --solo ciudades --pais AR --dry-run   # lista y arma solo las ciudades de AR con rectángulo
node src/cli.mjs publicar --solo ciudades --pais AR             # y las publica
```

- Son dos letras (`ar` se lee `AR`). Cualquier otra cosa (`A`, `ARG`, `1R`, vacío) **corta antes de leer la base y de
  escribir en el bucket**, con un mensaje que nombra el valor recibido.
- Un país válido sin ciudades vivas en `public.ciudad` lo dice con el país («no hay ciudades de AR en public.ciudad»);
  si tiene ciudades pero ninguna con rectángulo, dice «no hay ciudades de AR con rectángulo en public.ciudad».
- **Una corrida publica un solo país**, pero el catálogo puede nombrar ciudades de más de un país: cada paquete de
  ciudad lleva el `ambito_id` de SU ciudad, y es lo que la app usa para elegirlo. Los paquetes de los otros países
  no se tocan (se conservan como están). Los avisos de «sigue en el catálogo, pero …» se calculan contra
  `public.ciudad` entera (todos los países), así que publicar `AR` no avisa de que sobran los mapas de `UY`.
- **El nombre del paquete (`ciudad-<slug>`) sale del nombre de la ciudad, no del país.** Si la ciudad a publicar daría
  el mismo paquete que el de OTRA ciudad viva del catálogo (un «San José» de cada país), el publicador **se detiene
  antes de subir nada** y dice cuáles son; se resuelve cambiando el nombre de una de las dos en `public.ciudad`. Si la
  dueña del paquete ya no está viva, el nombre se reutiliza como en un renombre.
- `--solo departamentos` y `--solo uruguay` salen del catálogo de Uruguay (`tiles/datos/uruguay-osm.json`) y siguen
  siendo solo de Uruguay: con `--pais` distinto de `UY` se rechazan, sin tocar nada. Con `--solo estilo` o `--solo zonas`,
  `--pais` no cambia nada (el publicador lo avisa).

### Mapas de las zonas

Cada zona activa tiene **su** mapa: el polígono de la zona, siempre a zoom 15 (el zoom no se baja), cortado del mismo
build de Protomaps. El publicador (`tiles/src/zonas.mjs`) lee todas las zonas de `public.zona` y, por cada una:

- **activa** = viva, de una campaña y una ciudad de campaña vivas, y la campaña **no terminó hace más de 15 días**
  (las escrituras tienen 15 días de gracia, migración 0020; una campaña sin fecha de fin no termina);
- **cuándo se vuelve a cortar**: cuando cambia su polígono (`region_sha256`), cuando no tiene paquete, o cuando el
  archivo que nombra ya no está en el bucket (**solo** un 404 de Storage dice «no está»: con cualquier otra respuesta,
  un 429 o una caída, esa zona falla en esa corrida y **no se toca**, ni se republica ni se le retira su mapa vigente,
  hasta la próxima). **No** cuando Protomaps saca un build nuevo (a diario): igual que con las
  ciudades, un mapa nuevo solo porque cambió la fecha de la fuente le haría bajar el mapa de nuevo a cada teléfono.
  `--regenerar` (o la casilla del workflow) fuerza el corte;
- **el borde**: se corta por el polígono, **sin margen** (no hay *buffer*). `pmtiles extract --region` copia **teselas
  enteras** (de ~1 km de lado a zoom 15 en Montevideo), así que el borde de la zona trae la manzana completa. Si el
  borde cae justo sobre el corte de una tesela, lo cubre el paquete de la ciudad (HU-SYNC-011). Si al publicar la primera
  zona real se ve que el corte **no** es por teselas enteras, se pasa a `--bbox` con el rectángulo del polígono;
- **el orden**: corta, sube a `zonas/<al azar>.pmtiles` y **recién después** guarda el enlace en la zona (el teléfono
  nunca recibe un enlace a algo que todavía no está). La escritura es optimista (`sync_version`): si un coordinador
  editó la zona mientras se cortaba, no se la pisa y queda para la próxima corrida («en conflicto»);
- **el enlace**, `public.zona.paquete_mapa`:

  ```json
  { "archivo": "zonas/3f9c0a…e1.pmtiles", "tamano_bytes": 4812345, "sha256": "…", "zoom_max": 15,
    "region_sha256": "…", "actualizado_en": "2026-10-08T12:00:00Z",
    "anteriores": [ { "archivo": "zonas/…", "desde": "2026-10-01T12:00:00Z" } ] }
  ```

  Al guardarse sube `sync_version` de la zona, así que el teléfono lo baja por **delta**, sin esperar un sync completo;
- **el mapa anterior** pasa a `anteriores`, con la fecha, y se borra **a los 7 días** (un teléfono que lo estaba
  bajando lo termina; la gracia es la del catálogo). Si la zona **deja de estar activa** (se da de baja o termina su
  campaña + 15 días), su archivo pasa a `anteriores` y `paquete_mapa` queda sin archivo vigente;
- **huérfanos**: un archivo de `zonas/` que ninguna zona nombra y se subió hace más de 7 días se borra (solo si el
  nombre es de los que pone el publicador, y nunca si la lectura de zonas vino vacía);
- **una zona que no entra en 50 MB** a zoom 15 **falla** (no se parte como una ciudad ni baja de zoom: una zona es un
  barrio) y la corrida sigue con las demás. El error dice qué hacer: pedirle al coordinador que la achique o la divida en
  dos zonas; mientras tanto, el colportor usa el mapa de la ciudad.

Qué dice cada resultado en el log: `publicadas`, `sin cambios`, `retiradas`, `en conflicto`, `con falla`. El log no
lleva nunca el nombre del archivo ([§ Privacidad](#privacidad)).

Demora: hasta una hora desde que el coordinador guarda la zona hasta que el mapa nuevo está en el bucket (el
`schedule` de [§ Con GitHub Actions](#con-github-actions)). Mientras tanto el colportor no se queda sin mapa: el paquete
de su ciudad cubre su zona. La alternativa más rápida (un webhook de la base, con `pg_net`, que dispare el workflow al
guardar una zona) **implica un token de GitHub en Vault**: se descartó para no sumar un secreto.

### Qué se borra y cuándo

Un archivo publicado puede seguir en uso un buen rato después de que el catálogo dejó de nombrarlo: un teléfono
con la descarga pausada la retoma por `Range` sobre el archivo que empezó (HU-SYNC-010), y un panel abierto lee su
PMTiles por `Range` directo del bucket. Por eso **los 7 días se cuentan desde que el archivo salió del catálogo, no
desde que se subió**:

- cuando una corrida publica un catálogo que ya no nombra un archivo, lo anota en `retirados` con `desde` = ese
  momento; si en una corrida posterior sigue sin nombrarse y pasaron más de 7 días desde `desde`, se borra;
- qué se borra se decide **antes** de subir el catálogo, y el catálogo se sube **antes** de borrar: lo que está por
  borrarse ya sale de `retirados` en ese catálogo. Si el borrado falla, el catálogo ya quedó publicado y la
  corrida siguiente junta lo que quedó, por su fecha de subida (que es más vieja que su fecha de retiro, así que
  ya pasaron los 7 días);
- un archivo que **nunca figuró** en ningún catálogo (una subida que no llegó a publicarse, o la de otro publicador
  en curso) no tiene `desde`: para ese vale la fecha de subida como piso, también 7 días;
- **si el bucket no tiene catálogo** (alguien borró `catalogo.json` a mano), nadie sabe desde cuándo lo que hay dejó de
  ser el vigente: esa corrida **no borra nada** y anota en `retirados`, con la fecha de hoy, todo lo que el catálogo
  nuevo no nombra (con un aviso en el log). Vale también para `publicar --solo estilo`, que es el primer paso de
  «Publicar a mano»: si no, sube un catálogo sin paquetes y el `--solo ciudades` que sigue lo tomaría por un
  catálogo previo y borraría el mapa que ya estaba. Los 7 días se cuentan desde ahí
  (`tiles/test/publicar.test.mjs`, «sin catálogo previo…»; backend-supabase#76). Qué se borra se decide siempre con el
  catálogo **que se va a publicar**, no con el previo: un archivo retirado que esta corrida vuelve a nombrar no se borra.

Con la fecha de subida a secas (lo primero que se hizo) un mapa subido el 07/10 y reemplazado el 06/11 se borraba
en la misma corrida del 06/11, sin gracia alguna; lo reproduce y lo vigila la prueba de `tiles/test/publicar.test.mjs`
«republicar semanas después no borra en la misma corrida el mapa que acaba de dejar de ser el vigente».

### Con GitHub Actions

Workflow **Mapas** (`.github/workflows/tiles.yml`). Dos disparos:

- **A mano** (`workflow_dispatch`): elegir environment (`develop`, `staging`, `production`), qué publicar (`todo`,
  `estilo`, `ciudades`, `zonas`, `departamentos`), y opcionalmente una ciudad, un país (`pais`: vacío = `UY`; se pasa como `--pais` solo
  si viene lleno), una zona, un build, forzar el corte de las zonas (`regenerar`) o simular (`simulacro`). Corre las pruebas, publica y después `verificar`.
- **Cada hora** (`schedule`, minuto 17): `publicar --solo zonas`, para que una zona nueva o movida tenga su mapa en
  la hora siguiente, sin que nadie lo pida. **Una corrida programada no tiene quién elija el environment**: publica
  solo en los que tienen su variable de repo en `true` (Settings → Variables → Actions): `MAPAS_ZONAS_DEVELOP`,
  `MAPAS_ZONAS_STAGING`, `MAPAS_ZONAS_PRODUCTION`, como `DEPLOY_DEVELOP` en `deploy.yml`. Sin la variable, esa corrida
  no publica en ese environment (hoy ninguna está puesta: el `schedule` no hace nada hasta que Cristian la cree).

Un solo publicador por environment a la vez (`concurrency`): todos reescriben el mismo `catalogo.json` y las mismas
zonas, y una corrida programada que llega con otra en curso espera su turno.

No pide secretos nuevos: usa `SUPABASE_PROJECT_ID` (de ahí sale `https://<id>.supabase.co`) y
`SUPABASE_ACCESS_TOKEN`, los de `deploy.yml`, y con el token el CLI de Supabase pide la clave de servicio, que
no se guarda en ningún lado (`supabase projects api-keys`; **sin probar contra el proyecto real**). Si el
environment define `SUPABASE_SERVICE_ROLE_KEY` o `SUPABASE_URL` (por ejemplo, un dominio propio), se usan
esos. Los secretos llegan solo al paso «Publicar»; `npm ci`, `npm test` y la verificación no los ven (la
verificación solo recibe la dirección del proyecto, que no es secreta).

Como cualquier `workflow_dispatch` o `schedule`, corre desde el archivo de la rama por defecto (`production`): hasta
que esto llegue ahí, no aparece en Actions ni corre solo. Hasta entonces: a mano, desde una máquina.

### Publicar a mano

Es la primera publicación (decisión del 06/10): la hace Cristian a mano el jueves 08/10, desde PowerShell, en un
checkout de `develop`. Necesita `SUPABASE_URL` y la clave de servicio (`SUPABASE_SERVICE_ROLE_KEY`, de Project
Settings → API). **Nunca** a un archivo del repo, ni escrita en el comando, ni en el historial de la consola.

**Paso 0, antes de nada: Montevideo con su rectángulo en `public.ciudad` del proyecto de la demo.** Con la migración
0031 ya aplicada ([§ Antes de publicar](#antes-de-publicar)), pegá en el SQL Editor el bloque
[«Montevideo, lista para pegar»](guia-carga-manual.md#montevideo-lista-para-pegar-la-primera-ciudad-con-mapa) de la guía
de carga manual. Sirve en cualquier estado de la base y se puede repetir sin duplicar nada. Tiene que terminar mostrando
**una fila** con los cuatro valores del rectángulo.

**Paso 1: el estilo y las ciudades.** Son tres líneas de PowerShell:

```powershell
# 1. Con la clave de servicio copiada al portapapeles (se la guarda en la sesión y se vacía el portapapeles, para que no
#    quede ahí ni en el historial de Windows, Win+V):
$env:SUPABASE_SERVICE_ROLE_KEY = Get-Clipboard; Set-Clipboard -Value " "

# 2. El comando de Docker, con -e SUPABASE_SERVICE_ROLE_KEY SIN valor (Docker toma el de la sesión):
docker run --rm -v "${PWD}/tiles:/app" -w /app -e SUPABASE_URL=https://<proyecto>.supabase.co -e SUPABASE_SERVICE_ROLE_KEY node:22-bookworm sh -c "npm ci && node src/cli.mjs publicar --solo estilo && node src/cli.mjs publicar --solo ciudades && node src/cli.mjs verificar"

# 3. Al terminar, que la clave no quede en la sesión:
Remove-Item Env:SUPABASE_SERVICE_ROLE_KEY
```

(`node:22-bookworm` y no `-slim`: `pmtiles` necesita los certificados de la imagen completa.)

**Los 19 departamentos** (el nivel intermedio del catálogo de Uruguay, [§ El catálogo de Uruguay](#el-catálogo-de-uruguay-departamentos-y-ciudades-de-openstreetmap)):
`node src/cli.mjs publicar --solo departamentos` en el mismo comando, o desde Actions, workflow «Mapas» con `solo` =
`departamentos`, sin necesidad de una máquina con el CLI. `todo` no los publica (solo a pedido). `uruguay` (el archivo de
todo el país) **no** está entre las opciones del workflow: no se publica hasta el paso a Pro (decisión de Cristian del
03/12, backend-supabase#328); desde una máquina sigue disponible como `--solo uruguay`.

Tiene que terminar con «Todo bien» (el `verificar`). Si dice **«ciudades sin rectángulo: Montevideo»** o «no hay
ciudades con rectángulo», faltó el paso 0 o se cargó en otro proyecto. Si se detiene con «dos ciudades … el mismo
paquete», hay dos Montevideo vivas: dejá una.

**Ciudades de otro país:** el mismo comando con `--pais AR` ([§ Otro país](#otro-país---pais)); sin `--pais`, solo `UY`.

**Paso 2 (aparte; no hace falta para el Hito 1): las zonas.** Las mismas tres líneas, con esto dentro del `sh -c`:
`npm ci && node src/cli.mjs publicar --solo zonas`. Publica el mapa de cada zona activa y guarda su enlace en la zona.
Va aparte para que una zona con problemas nunca tape el resultado de las ciudades; el `schedule`
([§ Con GitHub Actions](#con-github-actions)) lo hace solo cuando esté prendido.

#### Antes de publicar

- la **migración 0031** en el proyecto (`public.ciudad` con `bbox_*` y `public.zona` con `paquete_mapa`): se aplica con
  `supabase db push` (después de `supabase link --project-ref <id del proyecto>`). **No cuentes con el deploy de
  `develop`**: `deploy.yml` corre solo al terminar la CI de `develop`, `staging` o `production` (nunca de una rama de
  feature) y, en `develop`, solo con la variable `DEPLOY_DEVELOP=true`. Si el proyecto tiene una migración pendiente
  numerada **antes** de otras ya aplicadas (pasa si entra la de #64), `db push` se niega y hay que usar
  `supabase db push --include-all`. Sin la 0031 el publicador falla al leer `public.ciudad`. Si la base ya tenía
  **una sola** Montevideo viva y sin rectángulo, la migración se lo pone sola;
- el paso 0 (Montevideo con su rectángulo) y, para las zonas, la campaña de la demo con sus ciudades y zonas (los seeds
  traen ciudades ficticias, sin rectángulo: no se publican);
- la migración 0029 (el bucket), con `db push`, o el publicador lo crea solo.

Después, el `verificar` del mismo comando confirma CORS, `Range` y el *preflight* contra el proyecto real, que es
lo que no se pudo probar sin credenciales. Más adelante, el workflow «Mapas», cuando llegue a `production`.

### Verificar

`node src/cli.mjs verificar` no necesita ninguna clave (prueba lo que ve cualquiera) y sale con código 1 si algo falla.
Un «aviso» no es un error: hoy es que el gateway no expone `Content-Range` al navegador, que pmtiles.js no necesita.

## Cómo se actualiza

| qué cambia | qué se hace | qué ven los teléfonos |
|---|---|---|
| un build nuevo de Protomaps (diario) | **nada** por defecto. Re-cortar cada vez le haría bajar a todos ~11 MB de mapa casi idéntico. Se publica a mano cuando el mapa de OSM cambió lo que importa (calles nuevas, un barrio) | un `version` nuevo en el paquete → «hay actualización» |
| el aspecto del mapa (paleta, números de puerta, letras, íconos) | una release nueva de [lib-mapa](https://github.com/Colportores/lib-mapa); acá, subir el tag en `tiles/package.json` y `package-lock.json`, probar, y publicar con `--solo estilo` (sube el estilo y el catálogo) | el panel, un `estilo.version` nuevo apenas se publica; la app, con su versión nueva que sube el tag (su estilo viaja con ella, ADR-019) |
| una ciudad nueva | cargarla en `public.ciudad` **con su rectángulo** ([guía de carga manual § 2](guia-carga-manual.md#2-ciudad)) y publicar (`publicar --solo ciudades`). No se toca ningún archivo del repo | una entrada nueva en el catálogo |
| el rectángulo de una ciudad | `UPDATE` de los cuatro `bbox_*` a la vez y publicar: sale un mapa nuevo | un `version` nuevo en el paquete |
| una ciudad que no entra en 50 MB | nada: la política la parte en dos o más archivos, siempre a zoom 15 | `partes` con dos o más archivos |
| quitar una ciudad | **no se quita sola** (ni al darla de baja ni al sacarle el rectángulo: el publicador avisa, y el aviso dice cómo seguir). Hay que sacarla a propósito: `publicar --solo ciudades --quitar ciudad-<slug>`; sus archivos se borran a los 7 días de haber salido | desaparece del catálogo |
| una zona nueva, o movida | nada: el `schedule` ([§ Con GitHub Actions](#con-github-actions)) o `publicar --solo zonas` | `paquete_mapa` nuevo en la zona, por delta |
| el mapa de una zona, aunque no se haya movido | `publicar --solo zonas --zona <id> --regenerar` | `paquete_mapa` con otro `sha256` |

### Cuando un coordinador edita una zona

Si cambia el polígono (o crea la zona), el `region_sha256` guardado ya no coincide, y la próxima corrida del `schedule`
vuelve a cortar esa zona y guarda su enlace nuevo ([§ Mapas de las zonas](#mapas-de-las-zonas)). La app ve la zona con su
`paquete_mapa` nuevo en el siguiente delta y baja solo ese archivo.

## Probar contra un Storage real

La base del job `migraciones` de CI no trae el servicio Storage (el schema `storage` está vacío), así que **la migración
`0029_bucket_mapas.sql` se saltea** ahí y **pgTAP 0036 también** (con un `skip` explícito). Para probarlas de
verdad, y el publicador de punta a punta, sin credenciales ni proyecto en la nube:

```sh
bash tiles/prueba-storage/correr.sh
```

Levanta la base de `compose.dev.yml`, el `storage-api` oficial, un PostgREST y un gateway que imita el CORS de
Supabase; aplica las migraciones (la 0029 crea el bucket), corre pgTAP 0036 completo, **carga Montevideo con el bloque
de la guía de carga manual** (lo extrae de `docs/guia-carga-manual.md`, sin copia: el que pega Cristian) y lo repite,
comprueba que **sin su rectángulo el publicador no publica nada ni sube nada**, publica el estilo y las ciudades con los
mismos dos comandos de «Publicar a mano» (recorte real, necesita red), comprueba que el `ambito_id` del catálogo es el
de la base y que `estilo.version` es el SHA-256 del estilo publicado (`tiles/prueba-storage/ambito-del-catalogo.mjs`),
corre `verificar`, comprueba que el publicador lee por la API autenticada (`tiles/prueba-storage/lectura-autenticada.mjs`),
publica de nuevo (tiene que dar «sin cambios») y comprueba que con la clave anónima no se escribe ni se lista, tampoco
`zonas/`. Después **crea una zona** en una campaña vigente, publica su paquete (recorte real por su polígono),
comprueba que el enlace quedó en `public.zona.paquete_mapa` con el mismo tamaño y SHA-256 del archivo del bucket, que el
catálogo público no lo nombra y que la consola no imprimió su nombre (`tiles/prueba-storage/zona-publicada.mjs`), y que
publicar las zonas otra vez no cambia nada (ni `sync_version`). Con `SOLO_BASE=1` se detiene después de los pgTAP de
Storage (hoy la 0036): sin red, sin recorte y sin cargar Montevideo. Es lo que corre CI. Baja imágenes la primera vez (`storage-api` ~1,4 GB, `node:22-bookworm` ~1,6 GB) y no construye ninguna.

### Qué corre CI y qué no

- **El job `storage`** (backend-supabase#75) corre `SOLO_BASE=1 bash tiles/prueba-storage/correr.sh` en cada PR y push:
  levanta la base y el `storage-api` oficial (de `ghcr.io`, el mismo digest que en ECR Public), espera a que Storage cree
  sus tablas, aplica las migraciones, comprueba que **la 0029 creó el bucket `mapas`** y corre **todos los pgTAP que
  dependen de Storage** (hoy, la 0036 completa). **Falla si la 0029 o alguno de esos tests se saltean**: pgTAP corre con
  `EXIGIR_STORAGE=1`, que convierte el `skip` de «la base no tiene Storage» en una falla, y el script además falla si
  algún test sale como `SKIP`. Un cambio que rompa el bucket o las políticas de `storage.objects` ya no pasa en verde.
  Tarda unos minutos, casi todo en bajar el `storage-api` (~1,4 GB).
- **Qué pgTAP corre ahí**: `correr.sh` toma todos los de `supabase/tests` que nombran `hay_storage` o las tablas de
  storage (`storage.buckets`, `storage.objects`). Una prueba nueva que dependa del servicio sigue el patrón de la 0036
  (`\if :hay_storage` … `\else` `skip`, y `fail()` cuando `EXIGIR_STORAGE=1`) y entra sola al job `storage`; en el job
  `migraciones` se saltea a la vista.
- **El job `migraciones`** sigue corriendo la 0029 y pgTAP 0036 contra un Postgres sin Storage: ahí se saltean (el `skip`
  queda a la vista en el log) y está bien, porque quien las ejercita es el job `storage`. Lo que se prueba ahí es que la
  migración no rompe el resto cuando falta el servicio.
- **El job `tiles`** (`npm ci && npm test`) prueba el publicador contra un Storage de mentira.
- **Lo que CI no corre**: lo que necesita red y recorte real (publicar el estilo y las ciudades, `verificar`, las zonas)
  y la carga de Montevideo con el bloque de `docs/guia-carga-manual.md` (dos veces, una sola ciudad). Eso sigue siendo
  `bash tiles/prueba-storage/correr.sh` entero, a mano, cuando se toca el publicador o ese bloque de la guía.
- Para probar en la máquina lo mismo que CI: `docker compose -f compose.dev.yml build cli` (una sola vez) y
  `SOLO_BASE=1 bash tiles/prueba-storage/correr.sh`. Para ver el `skip` o la falla sin Storage, contra una base sin él
  (la de `compose.dev.yml`): `docker compose -f compose.dev.yml run --rm -e EXIGIR_STORAGE=1 cli bash scripts/db-test.sh`
  falla en la 0036; sin la variable, se saltea. Con `-e`: una variable puesta delante de `docker compose` no entra al
  contenedor y la 0036 daría `PASS` con el `skip`.

## El catálogo de Uruguay: departamentos y ciudades de OpenStreetMap

Decisión de Cristian del 23/10, «Área depto» (backend-supabase#68, implementada en #139): **«Lista fija con el publicador»**,
con su nota: «Lista fija, pero todos los departamentos y ciudades de Uruguay que ya se carguen de OSM, así los nombres
coinciden, no hay malos typos». Los nombres de departamentos y ciudades salen de **una sola lista**, la de OpenStreetMap, y
ya no se escriben a mano: el departamento se elige, nunca se tipea. Así Lucía, en Rivera, baja el mapa de todo su
departamento y el nombre de su ciudad y el del departamento coinciden con los del paquete.

La lista es [`tiles/datos/uruguay-osm.json`](../tiles/datos/uruguay-osm.json):

| Clave | Qué trae |
|---|---|
| `fuente` | De dónde salió: © OpenStreetMap contributors, ODbL 1.0, la vía (Overpass), **de qué día son los datos de OSM** (`datos_osm_de`) y cuándo se armó la lista (`generado_en`) |
| `pais` | Uruguay y su rectángulo `[oeste, sur, este, norte]` (la relación `relation/287072`) |
| `departamentos` | Los 19, con su nombre de OSM («Paysandú», «Río Negro», «Treinta y Tres»…), su código ISO 3166-2 y su rectángulo |
| `ciudades` | Las ciudades, pueblos y villas (`place` = `city`, `town` o `village`) con nombre: su departamento, su centro y su rectángulo **cuando OSM trae el límite** (el límite administrativo de nivel 8 con el mismo nombre que contiene al centro; si un lugar está mapeado como área, el suyo). Sin límite en OSM, `bbox` es `null` en esta lista (**no se inventa ahí**: la lista dice lo que OSM trae); las 11 ciudades que están en ese caso llevan en `public.ciudad` un cuadrado aproximado de 4 x 4 km, por decisión de Cristian ([abajo](#las-ciudades-sin-área-en-osm-un-cuadrado-aproximado-de-4-x-4-km)) |
| `descartados` | Lo que se dejó afuera al armarla, con el motivo: un pueblo repartido entre departamentos (OSM lo mapea con un solo nodo: Agraciada, Merinos, Tambores, Cerro Chato) queda en uno solo, el que fija `DEPARTAMENTO_DE_LOS_PUEBLOS_REPARTIDOS` en `tiles/src/uruguay.mjs`, y uno nuevo que no figure ahí cae en el primero A-Z y se anota para decidirlo; dos del mismo nombre en un departamento son uno (queda el de mayor categoría y población) |

Se arma con `node src/cli.mjs catalogo-uruguay` (Overpass, de a una consulta y con espera creciente si el servidor está
saturado; `--overpass URL` o `OVERPASS_URL` para usar otro servidor). El comando valida la lista antes de escribirla y,
con `--funcion-sql <archivo>`, escribe también la función de la base. **No se actualiza sola**: cambiarla es un commit
(se ve en el diff qué ciudad apareció o cambió) y una migración nueva.

De esa lista salen tres cosas:

1. **La base** ([migración 0109](../supabase/migrations/20261027000000_0109_catalogo_de_ciudades_de_uruguay_osm_origen_y_alta_a_mano.sql)):
   `public.catalogo_osm_uruguay()` es la misma lista dentro de la base (un test del publicador,
   `tiles/test/catalogo-en-la-base.test.mjs`, falla si difieren) y `public.cargar_catalogo_ciudades()` la carga en
   `public.ciudad` **sin borrar ni duplicar**: empareja por nombre y departamento normalizados (sin tildes ni mayúsculas;
   también con las dadas de baja, que no se vuelven a crear), marca `origen = 'OSM'` a las que casan, agrega las que faltan
   y **avisa** de las que ya estaban y no casan (quedan como estaban, `origen = 'MANUAL'`). Es idempotente. La migración
   la corre una vez; en una base sin el país Uruguay no carga nada y lo dice (se corre después, con
   [`guia-carga-manual.md` § 1 y § 2](guia-carga-manual.md#2-ciudad)). `public.departamentos_de_uruguay()` devuelve los 19
   A-Z: es lo que leen los selectores del panel (front-coordinadores-web#80).
2. **El publicador**: corta el paquete de cada **departamento** y el de **todo Uruguay** con esos rectángulos, no con
   los de `public.ciudad` (`publicar --solo departamentos` y `publicar --solo uruguay`; no entran en `publicar` sin
   `--solo`, porque son archivos de cientos de MB). En el catálogo del bucket (`catalogo.json`):

   | Paquete | `id` | `ambito_id` | Archivo |
   |---|---|---|---|
   | Departamento | `departamento-<slug>` (`departamento-san-jose`) | el **nombre normalizado** del departamento (`san jose`, `rio negro`): sin tildes, en minúsculas, espacios colapsados; es el mismo texto con el que el panel agrupa y con el que la app lo compara con el departamento de la ciudad del colportor | `paquetes/departamento/<slug>.<sha12>.pmtiles` |
   | Todo Uruguay | `uruguay-uruguay` | **ninguno** (cubre cualquier lugar; hay uno solo) | `paquetes/uruguay/uruguay.parte<N>de<M>.<sha12>.pmtiles`, una por parte |

   Las mismas garantías que las ciudades: se mira todo antes de subir, el catálogo va último, repetir no sube nada y lo que
   dejó de estar en el catálogo se borra a los 7 días. El tope por archivo es de **50 MB** («Límite Pro», 30/11; pesos
   medidos en [§ Tamaño](#cuánto-pesan-departamento-y-uruguay-medido-el-3011)): cada departamento va en un archivo y todo
   Uruguay (191 MB) en partes. El Uruguay de un solo archivo publicado antes, si lo hubiera, queda en `retirados` con su
   gracia de 7 días al publicarlo partido. Uruguay en un archivo, con Pro: backend-supabase#328.
   Los tres niveles comparten el catálogo y su `retirados`: cada corrida (`--solo ciudades`, `departamentos` o
   `uruguay`) mira los archivos de **todos** los niveles, así no le quita a otro nivel la fecha de su retiro, pero
   **solo borra los de su nivel** (lo de los otros lo borra su propia corrida, cumplida la gracia;
   `tiles/test/gracia-entre-niveles.test.mjs`).
3. **El alta a mano** (abajo): el departamento de una ciudad nueva se valida contra esta lista.

### Las ciudades sin área en OSM: un cuadrado aproximado de 4 x 4 km

Decisión de Cristian del 30/11, «Sin área OSM»: **«cuadrado aproximado… un 4x4 por ahora en producción también (issue para
arreglarlo con el Pro)»** (arreglo de fondo: backend-supabase#328). La regla «no se inventa un rectángulo» de arriba
vale para la lista de OSM, no para la base: las **11 ciudades** de la lista que OSM no delimita (Balneario Solís, Estanzuela,
Guazú-Virá, Hipódromo, Las Toscas de Caraguatá, Las Violetas, Mal Abrigo, Minas de Narancio, Playa Linda, San Luis y Santa
María; en la lista de OSM «Balnerario Solís» y «Santa Maria», como las escribe OSM) llevan en `public.ciudad` un rectángulo
**aproximado de 4 x 4 km** centrado en su `lat_centro`/`lon_centro`, y con él el publicador les corta y publica su paquete
como a cualquier otra ciudad (el corte se alinea después a la grilla de teselas z12, así que el mapa es algo más grande).

- **Se reconoce y se reemplaza**: `ciudad.bbox_aproximado = true` (migración 0213). Al cargar el límite real se actualizan
  los cuatro `bbox_*` **y** se pone `bbox_aproximado = false`; la base no deja marcar como aproximada una ciudad sin
  rectángulo.
- **Cómo se carga**: la migración 0213 se lo pone a las 11 que ya estén (la demo); `cargar_catalogo_ciudades()` se lo pone a
  las que cargue después (producción, donde la lista se carga cuando exista el país Uruguay) y devuelve cuántas en
  `rectangulos_aproximados`. Solo a ciudades **vivas de Uruguay, sin rectángulo y que la lista trae sin límite**: nunca a
  una ciudad con rectángulo (de OSM o cargado a mano), dada de baja, cargada a mano que no figura en la lista ni de otro
  país. Es idempotente.
- **Para publicar los 11 paquetes**: `publicar --solo ciudades` (tiles.yml), como siempre; sin cambios en el publicador.

### Una ciudad que no está en OSM: el alta a mano

Decisión de Cristian del 23/10, «Fuera de OSM»: **«A mano, con el departamento de la lista»**. Si un pueblo o barrio no
está en la lista de OSM, Administración lo agrega escribiendo **solo su nombre**; el departamento se elige de la lista,
nunca se escribe. Mientras no haya panel de Administración, es una llamada desde el SQL Editor
([`guia-carga-manual.md` § 2](guia-carga-manual.md#2-ciudad)):

```sql
select * from public.agregar_ciudad_a_mano('Pueblo Nuevo', 'Rivera');
```

- Queda con `origen = 'MANUAL'`, **sin rectángulo** (sin mapa propio hasta tener su área) y con el centro del departamento
  elegido (la columna es obligatoria y no hay otro dato del que partir; se corrige con un `UPDATE`).
- **El aviso de parecido no frena.** La ciudad se crea igual y la función devuelve en `parecidas` las que ya estaban y se
  le parecen (hasta 10), cada una con su `motivo`: `IGUAL` (mismo nombre en el mismo departamento: casi seguro una
  repetida; si lo es, se da de baja la sobrante), `MISMO_NOMBRE_OTRO_DEPARTAMENTO` (hay dos «San José»: es válido) o
  `PARECIDO` (una letra de diferencia, dos si el nombre pasa de 8, o uno contiene al otro).
- Errores: `CD002` nombre en blanco o de más de 100 caracteres; `CD003` el departamento no es uno de los 19 (se compara sin
  tildes ni mayúsculas y se guarda como está en la lista); `CD004` la base no tiene el país Uruguay. Solo `service_role`
  (y quien corre desde el SQL Editor) la ejecuta.

## Qué falta

- **Departamento y todo Uruguay**: el código está (#139 la lista y el corte; #68 el tope de 50 MB, el departamento en un
  archivo, Uruguay partido y la medición). En producción los publica `tiles.yml` después del primer deploy
  (`publicar --solo departamentos` y `--solo uruguay`). Con Pro, el bucket a 2 GiB y Uruguay en un archivo:
  backend-supabase#328.
- **Las ciudades**: las de OpenStreetMap ya están cargadas por la 0109, pero **solo tienen mapa propio las que traen
  rectángulo**. Las 11 de 350 que OSM no delimita llevan, desde la 0213 (#327), un cuadrado aproximado de 4 x 4 km y se
  publican con él hasta el arreglo con Pro (#328). Medir cuánto pesa cada una de las que sí; la política de tamaño se
  ocupa del resto.
- **El contrato del sync**: `zona.paquete_mapa` (y `ciudad.bbox_*`) ya viajan en el pull, porque el pull serializa todas
  las columnas, pero **no están en `docs-organizacion/contrato`**. Entran en un PR de docs aparte, que revisa Bruno
  (decisión de Cristian): hasta entonces la app puede leerlas pero el contrato no las promete.
- Que front-colportores-mobile#189 soporte paquetes de **varias partes** (una fuente por parte) si alguna ciudad lo
  necesita, y que baje el mapa de la zona desde `paquete_mapa` (el motor de sync es de otro issue).
- Un mapa de zona que no entra en 50 MB no se parte: si una zona real es tan grande, hay que decidir qué hacer.

## Decisiones tomadas el 06/10

- **Área ciudad** (`backend-42-area-ciudad`): cada ciudad guarda su rectángulo en `public.ciudad` (migración 0031); el
  publicador publica las que lo tienen. No hay ninguna lista en el repo.
- **Zona pública** (`backend-42-zona-publica`): los paquetes de zona **no** van en el catálogo público; cada zona guarda
  el enlace a su paquete y le llega al colportor con su zona por el sync, con un nombre de archivo que no se puede adivinar.
- **Contrato**: `zona.paquete_mapa` entra al contrato en un PR de docs aparte, que revisa Bruno.

## Decisiones tomadas el 23/10

- **Área depto** (`backend-68-area-depto`): «Lista fija con el publicador». La lista de departamentos y ciudades de Uruguay es
  la de OpenStreetMap, guardada en el repo con su fuente, su fecha y su atribución; el departamento se elige, nunca se escribe.
- **Fuera de OSM** (`backend-68-fuera-de-osm`): «A mano, con el departamento de la lista»: solo el nombre, aviso de parecido que
  no frena, marcada `MANUAL` y sin mapa propio hasta tener su área.
- **Tope Pro**: «Un archivo, hasta 2 GB» para departamento y Uruguay. **Cambiada el 30/11** («Límite Pro», abajo).

## Decisiones tomadas el 30/11

- **Límite Pro** (backend-supabase#68): «Sigue gratis: partir Uruguay». El bucket se queda en 50 MiB (no hay migración que
  lo suba); cada departamento sale en un archivo y todo Uruguay partido en archivos de 50 MB (`politica.mjs`, `validar`).
  El bucket a 2 GiB y Uruguay en un solo archivo, para el día que se pase a Pro: backend-supabase#328.

## Licencias y atribución

- Datos: © OpenStreetMap contributors, **ODbL 1.0**, vía los builds de [Protomaps](https://protomaps.com/).
  La atribución va en el estilo y en el catálogo; la app y el panel tienen que mostrarla.
- La lista de departamentos y ciudades (`tiles/datos/uruguay-osm.json`) también es de OpenStreetMap: © OpenStreetMap
  contributors, **ODbL 1.0**, consultada por Overpass API; lleva su atribución y la fecha de los datos en `fuente`.
- Capas del estilo: `@protomaps/basemaps` (BSD-3-Clause). Tipografía Noto Sans (OFL) y sprites (MIT): vienen de
  lib-mapa con sus avisos (`NOTICE.md` y `assets/NOTICE.md` de [lib-mapa](https://github.com/Colportores/lib-mapa)).
