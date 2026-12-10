# mcp-reaper

Servidor **MCP (Model Context Protocol)** para controlar **REAPER DAW** desde cualquier agente o cliente MCP como **Antigravity**, **Claude Code**, **OpenCode** o **Cursor**.

Permite leer y editar proyectos, controlar transporte y mixer, escribir y leer notas MIDI/CC, gestionar plugins FX y sus parámetros, automatizar envolventes, renderizar stems/master, ejecutar código Lua ReaScript y **darle "oídos" al agente** mediante análisis DSP (LUFS, RMS, True Peak, correlación estéreo y espectro FFT en 6 bandas) y clips de previsualización WAV.

---

## Arquitectura

```
Cliente MCP (Antigravity / Claude Code / OpenCode / Cursor)
        │  MCP (stdio / SSE / streamable-http)
        ▼
  mcp-reaper (Python · MCP SDK v2 · FastMCP / MCPServer · numpy)
        │  IPC JSON atómico (/tmp/mcp_reaper_ipc o %TEMP%\mcp_reaper_ipc)
        ▼
  mcp_reaper_bridge.lua (ReaScript defer loop dentro de REAPER · 0 dependencias)
        │  API nativa reaper.*
        ▼
      REAPER DAW (Linux / macOS / Windows)
```

### Por qué un bridge en Lua y no `reapy`
- **Cero dependencias dentro de REAPER:** Lua viene integrado de serie en REAPER en Linux, macOS y Windows (no necesitas configurar `libpython` ni entornos virtuales dentro de REAPER).
- **Operaciones en lote con Undo automático:** Cada acción de escritura se envuelve en un bloque de `Undo` de REAPER (`Ctrl+Z` revierte la operación completa).
- **Guarda de instancia única y heartbeat:** Si recargas el script, la instancia anterior se cierra limpiamente sin duplicar procesos.

---

## Requisitos

- **REAPER** (Linux, macOS o Windows)
- **Python 3.10+** y [**uv**](https://docs.astral.sh/uv/)

---

## Instalación

### 1. Clonar e instalar dependencias

```bash
git clone https://github.com/marragar/ReaperMCP.git mcpReaper
cd mcpReaper
uv sync
```

### 2. Instalar el bridge Lua en REAPER

El proyecto incluye un instalador automático que detecta la carpeta de recursos de REAPER en Linux (`~/.config/REAPER`), macOS (`~/Library/Application Support/REAPER`) y Windows (`%APPDATA%\REAPER`):

```bash
# Copia el script a <REAPER>/Scripts/mcp_reaper/mcp_reaper_bridge.lua
# y añade auto-arranque en Scripts/__startup.lua para que se inicie al abrir REAPER
uv run mcp-reaper-install --autostart
```

Si usas una ruta personalizada de REAPER:

```bash
uv run mcp-reaper-install --reaper-dir /ruta/a/REAPER --autostart
```

> **Arranque manual (sin `--autostart`):** En REAPER pulsa `?` (*Actions → Show action list*), haz clic en **New action... → Load ReaScript...**, selecciona `Scripts/mcp_reaper/mcp_reaper_bridge.lua` y ejecútalo. Verás `[mcp_reaper] Bridge v0.1.0 started` en la consola de ReaScript.

---

## Configuración en clientes MCP

Sustituye `/RUTA/A/mcpReaper` por la ruta absoluta donde clonaste este repositorio.

### Claude Code

```bash
claude mcp add reaper -- uv --directory /RUTA/A/mcpReaper run mcp-reaper
```

O en el archivo `.mcp.json` de tu proyecto:

```json
{
  "mcpServers": {
    "reaper": {
      "command": "uv",
      "args": ["--directory", "/RUTA/A/mcpReaper", "run", "mcp-reaper"]
    }
  }
}
```

### OpenCode

En `~/.config/opencode/opencode.json` (o `opencode.json` del proyecto):

```json
{
  "mcp": {
    "reaper": {
      "type": "local",
      "command": ["uv", "--directory", "/RUTA/A/mcpReaper", "run", "mcp-reaper"],
      "enabled": true
    }
  }
}
```

### Antigravity

En `~/.gemini/antigravity/mcp_config.json`:

```json
{
  "mcpServers": {
    "reaper": {
      "command": "uv",
      "args": ["--directory", "/RUTA/A/mcpReaper", "run", "mcp-reaper"]
    }
  }
}
```

### Opciones de línea de comandos

```bash
uv run mcp-reaper --help
# --transport {stdio,sse,streamable-http}  (por defecto: stdio)
# --ipc-dir /ruta/personalizada            (o variable de entorno MCP_REAPER_IPC_DIR)
```

---

## Herramientas disponibles (47 tools)

### 1. Conexión, Acciones y Scripting (`tools/scripting.py`)
| Herramienta | Descripción |
| :--- | :--- |
| `ping_reaper` | Comprueba la conexión con REAPER, versión, SO y proyecto activo. |
| `run_action` | Ejecuta cualquier Action ID numérico (ej. `40044`, `40101`) o comando nombrado (`_SWS_...`) en sección `main` o `midi`. |
| `execute_lua` | Ejecuta código Lua ReaScript arbitrario dentro de REAPER con acceso total a `reaper.*` y captura de `print()`. |

### 2. Transporte, Proyecto, Marcadores y Regiones (`tools/transport.py`)
| Herramienta | Descripción |
| :--- | :--- |
| `get_project_info` | Devuelve nombre, ruta, BPM, compás, estado de reproducción, cursor, rango de loop, sample rate y nº de pistas. |
| `transport` | Controla `play`, `stop`, `pause`, `record`, `toggle_repeat`, `goto_start` y `goto_end`. |
| `set_cursor_position` | Mueve el cursor de edición por segundos o beats. |
| `set_loop_points` | Configura los puntos de loop / selección temporal y activa o desactiva repeat. |
| `set_tempo` | Cambia el tempo (BPM) y opcionalmente el compás en un punto del timeline. |
| `save_project` | Guarda el proyecto actual (o abre *Guardar como* con `save_as=True`). |
| `undo` / `redo` | Deshace o rehace `N` pasos en el historial de REAPER. |
| `list_markers_and_regions` | Lista todos los marcadores y regiones con ID, nombre, posición, fin y color. |
| `add_marker_or_region` | Crea un marcador o región con nombre, posición y color hexadecimal (`#RRGGBB`). |
| `delete_marker_or_region` | Elimina un marcador o región por su ID. |

### 3. Pistas, Mixer y Routing (`tools/tracks.py`)
| Herramienta | Descripción |
| :--- | :--- |
| `list_tracks` | Lista todas las pistas (y el Master) con volumen (dB), pan, mute, solo, rec arm, color, carpeta, nº de FX e ítems. |
| `create_track` | Crea una nueva pista en el índice indicado con nombre, volumen, pan y color opcionales. |
| `delete_track` | Elimina una pista por índice (`0`-based). |
| `set_track_properties` | Modifica nombre, `volume_db`, `pan` (`-1.0` a `1.0`), `mute`, `solo`, `rec_arm`, `color`, `folder_depth` o `selected`. Usa `track_index=-1` para el Master. |
| `get_track_sends` | Lista todos los envíos de audio/MIDI de una pista. |
| `create_track_send` | Crea un envío entre pistas con volumen, pan, mute y modo (`0` post-fader, `1` pre-FX, `3` post-FX). |
| `delete_track_send` | Elimina un envío por índice. |

### 4. MIDI e Ítems (`tools/midi_items.py`)
| Herramienta | Descripción |
| :--- | :--- |
| `list_items` | Lista ítems de audio y MIDI de una pista o de todo el proyecto. |
| `create_midi_item` | Crea un ítem MIDI vacío por beats o segundos. |
| `insert_audio_file` | Inserta un archivo de audio o MIDI desde disco en una pista y posición. |
| `modify_item` | Mueve, redimensiona, renombra, mutea, ajusta fades/ganancia o elimina un ítem. |
| `split_item` | Divide un ítem en una posición exacta en segundos. |
| `get_midi_notes` | Lee todas las notas MIDI (pitch, velocity, canal, inicio y duración en beats/segundos). |
| `insert_midi_notes` | Inserta lotes de notas MIDI en una sola operación (con opción `clear_existing`). |
| `clear_midi_notes` | Borra todas las notas de un ítem MIDI o solo las de un `pitch` concreto. |
| `get_midi_cc` / `insert_midi_cc` | Lee o inserta por lotes eventos MIDI CC (modulación, expresión, sustain, etc.). |

### 5. FX y Plugins (`tools/fx.py`)
| Herramienta | Descripción |
| :--- | :--- |
| `list_track_fx` | Lista los plugins VST/VST3/LV2/CLAP/JSFX de una pista (o Master `-1`), indicando estado, bypass, preset y nº de parámetros. |
| `add_track_fx` | Inserta un plugin por nombre (ej. `ReaEQ`, `ReaComp`, `VST3: NAM Evo`, `LV2i: DrumGizmo`). |
| `remove_track_fx` | Elimina un plugin por índice. |
| `set_fx_enabled` | Activa o pone en bypass un plugin. |
| `list_fx_params` | Lista los parámetros de un plugin con su valor normalizado (`0.0–1.0`) y su valor formateado (Hz, dB, ms...). |
| `set_fx_param` | Modifica un parámetro por índice o coincidencia de nombre. |
| `set_fx_preset` | Carga un preset por nombre, índice o navegación relativa (`+1` / `-1`). |
| `show_fx_ui` | Abre o cierra la ventana flotante de un plugin en REAPER. |

### 6. Automatización y Renderizado (`tools/automation.py`)
| Herramienta | Descripción |
| :--- | :--- |
| `list_track_envelopes` | Lista las envolventes activas de una pista. |
| `get_envelope_points` | Lee los puntos de una envolvente de pista (`Volume`, `Pan`, `Mute`) o de un parámetro de FX. |
| `add_envelope_points` | Inserta puntos de automatización (con soporte de `value_db` para volumen y formas de curva). |
| `clear_envelope_points` | Elimina puntos de automatización en un rango temporal o en toda la envolvente. |
| `render_project` | Configura carpeta, patrón, rango (`entire_project`, `time_selection`, `regions`, `custom`), fuente (`master`, `stems`, `master_and_stems`), sample rate y canales, y lanza el render. |

### 7. "Oídos" y Análisis de Mezcla (`tools/analysis.py`)
| Herramienta | Descripción |
| :--- | :--- |
| `get_track_meters` | Lee en tiempo real los medidores de pico L/R (en dBFS) y banderas de clipping del Master y de cada pista. |
| `render_preview_clip` | Renderiza un clip WAV corto a partir de un marcador (ej. `"Estribillo 1"`) o rango temporal — del Master o de una pista en solo — **preservando y restaurando** automáticamente tu configuración de render y solos. Permite a agentes multimodales escuchar el audio real. |
| `analyze_mix` | Renderiza un fragmento (o analiza un WAV existente) con `numpy` y devuelve un informe técnico completo: **LUFS aproximados (K-weighted), RMS, Peak, Crest Factor, clipping, correlación/anchura/balance estéreo, espectro FFT en 6 bandas** (Sub, Bass, Low-Mids, Mids, Presence, Air), picos resonantes principales y observaciones objetivas de mezcla. |

### Recursos MCP en vivo
- `reaper://project/info` — Snapshot JSON en tiempo real del estado del proyecto.
- `reaper://tracks` — Snapshot JSON en tiempo real de todas las pistas y el mixer.

---

## Desarrollo y Tests

```bash
uv run pytest -v
```

---

## Seguridad

`execute_lua` y `run_action` ejecutan código y acciones arbitrarias dentro de REAPER con los permisos de tu usuario: usa el servidor solo con agentes en los que confíes y revisa lo que piden ejecutar. El bridge lee las órdenes de una carpeta local (`/tmp/mcp_reaper_ipc` por defecto), así que no se recomienda en equipos compartidos con otros usuarios.

## Licencia

[MIT](LICENSE)
