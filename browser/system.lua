-- System functions the browser needs besides the window.
return require(jit.os == "Windows" and "browser.system_windows" or "browser.system_posix")
