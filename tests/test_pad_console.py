"""Compile the production console backend against minimal host API stubs."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ConsoleTests(unittest.TestCase):
    def test_real_backend_headless_errors_and_recovery(self):
        vswhere = Path(os.environ.get('ProgramFiles(x86)', 'C:/Program Files (x86)')) / 'Microsoft Visual Studio/Installer/vswhere.exe'
        installation = subprocess.check_output(
            [str(vswhere), '-latest', '-products', '*', '-property', 'installationPath'], text=True).strip()
        self.assertTrue(installation, 'MSVC is required')
        vcvars = Path(installation) / 'VC/Auxiliary/Build/vcvars64.bat'
        with tempfile.TemporaryDirectory(prefix='k9_console_') as temporary:
            directory = Path(temporary)
            headers = {
                'fcntl.h': 'enum { F_GETFL=1, F_SETFL=2, O_NONBLOCK=4 }; int fcntl(int, int, ...);',
                'stdio.h': 'extern void* k9_stdin; #define stdin k9_stdin',
                'unistd.h': '#include <stddef.h>\ntypedef long ssize_t; ssize_t read(int,void*,size_t); int fileno(void*);',
                'freertos/FreeRTOS.h': 'typedef unsigned int TickType_t; extern unsigned int test_tick_ms; #define pdMS_TO_TICKS(ms) ((ms)/test_tick_ms)',
                'freertos/task.h': '#include <freertos/FreeRTOS.h>\nvoid vTaskDelay(TickType_t);',
                'linenoise/linenoise.h': '#include <unistd.h>\nvoid linenoiseSetReadFunction(ssize_t (*)(int,void*,size_t));',
            }
            for name, content in headers.items():
                path = directory / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('#pragma once\n' + content.replace('; #define', ';\n#define') + '\n', encoding='utf-8')
            source = ROOT / 'firmware/esp32_pad/main/k9_console.c'
            harness = ROOT / 'tests/test_pad_console_native.c'
            command = (f'call "{vcvars}" && cl /nologo /std:c11 /W4 /WX /I"{directory}" '
                       f'/Fe:console_test.exe "{source}" "{harness}" && console_test.exe')
            # Pass cmd syntax directly: list2cmdline would backslash-escape the
            # quotes, which cmd.exe does not interpret as quote escaping.
            subprocess.run('cmd /d /s /c "' + command + '"', cwd=directory, check=True)


if __name__ == '__main__':
    unittest.main()
