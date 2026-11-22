#!/usr/bin/env python3
"""Diagnostic only: run unchanged YoWASP Yosys with a 64 MiB Wasm stack.
Keep separate from the fixed-settings synthesis comparison.
"""
import sys,threading,wasmtime
from wasmtime import _bindings
_original_config=wasmtime.Config
class LargerStackConfig(_original_config):
    def __init__(self):
        super().__init__()
        _bindings.wasmtime_config_async_stack_size_set(self.ptr(),128*1024*1024)
        self.max_wasm_stack=64*1024*1024
wasmtime.Config=LargerStackConfig
threading.stack_size(128*1024*1024)
from yowasp_yosys import run_yosys
sys.exit(run_yosys(sys.argv[1:]))
