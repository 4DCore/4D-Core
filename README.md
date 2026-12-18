<img src="logo/logo.svg" width="112" alt="4D Core logo">

# 4D Core

A small browser engine in LuaJIT where **time is part of the data**, with a working
test browser.

![The demo page rewound to an earlier version](screenshot.png)

Every change to a page is a version. Drag the slider at the bottom back, see the page
as it was, and keep going from there. Loading is part of the history too: you can rewind
a page to the moment before its images came.

![A Wikipedia article](wikipedia.png)

## Run

**Windows:** install [LuaJIT 2.1](https://luajit.org/) with `winget install DEVCOM.LuaJIT`,
then double-click `4D Browser.cmd`.

**Linux and macOS:** install the packages and run `sh 4d-browser.sh`.

```
macOS            brew install luajit sdl2 sdl2_ttf sdl2_image
Debian, Ubuntu   sudo apt install luajit curl fontconfig libsdl2-2.0-0 libsdl2-ttf-2.0-0 libsdl2-image-2.0-0
Fedora           sudo dnf install luajit curl fontconfig SDL2 SDL2_ttf SDL2_image
Arch             sudo pacman -S luajit curl fontconfig sdl2 sdl2_ttf sdl2_image
```

Only the Windows version has been tested so far. If it fails on your system, please open
an issue with the error text.

| Keys | Action |
|---|---|
| Ctrl + L | address bar: an address or a search |
| Alt + ← → | back and forward between pages |
| ← → or the slider | back and forward in time |
| Enter, End | continue from the past, return to now |

## How it works

Everything on a page is a cell in one dependency graph. A cell keeps a list of values,
each with the range of versions in which it is valid, so going back is a lookup, and a
change recomputes only what depends on it.

| Path | Role |
|---|---|
| `core/` | the graph, the document, the page |
| `modules/` | HTML, CSS, style, layout, painting, page scripts |
| `platform/` | windows and drawing: Direct2D, SDL2 |
| `browser/` | the test browser; the engine does not depend on it |

Pages are scripted in Lua; see `pages/demo.html`.

## Not there yet

JavaScript, grid, float, position, `:hover`, animation, text selection, cookies, process
isolation. Scripts from the web never run, but this is a test program: do not use it as
your everyday browser.

Patches are welcome.

## Logo

The star is the shadow of a four-dimensional shape, the
[5-cell](https://en.wikipedia.org/wiki/5-cell), seen from the right angle.

## License

[MIT](LICENSE)
