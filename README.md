# Tianova

Suite ofimática nativa para macOS.

| Aplicación | Uso | Estado |
|---|---|---|
| **Scriptian** | Documentos (`.docx`) | 0.1, en desarrollo |
| **Cellian** | Hojas de cálculo | Pendiente |
| **Deckian** | Presentaciones | Pendiente |

## Compilar

Requiere macOS 14 o posterior y Xcode 16 o posterior. No hay dependencias externas.

```sh
open Apps/Scriptian/Scriptian.xcodeproj      # y pulsar ⌘R
swift test --package-path Packages/TianovaKit
```

## Estructura

- `Packages/TianovaKit/Sources/TianovaOOXML`: contenedor ZIP y OOXML, común a las tres aplicaciones.
- `Packages/TianovaKit/Sources/ScriptianKit`: lectura y escritura de `.docx`, editor e interfaz.
- `Apps/Scriptian`: aplicación (arranque, icono, permisos).
- `scripts/make-icon.swift`: genera el icono de Scriptian.

## Scriptian 0.1

Páginas reales, estilos, formato de texto y párrafo, listas multinivel, tablas, imágenes, vínculos,
buscar y reemplazar, ortografía, configuración de página, impresión y exportación a PDF.

### Compatibilidad con Word

- **Se conserva aunque no se muestre:** encabezados y pies de página, temas, y propiedades de texto, párrafo y tabla que Scriptian no interpreta.
- **No se conserva:** control de cambios, comentarios, notas al pie, campos (índices, fechas), ecuaciones, formas, gráficos, tablas anidadas, secciones múltiples y posición de imágenes flotantes. Al abrir un documento que los contiene, Scriptian avisa y ofrece trabajar en una copia.
- **No se abre:** `.doc`, documentos con contraseña y OOXML estricto.
- Los encabezados y pies de página tampoco aparecen al imprimir ni en el PDF.
