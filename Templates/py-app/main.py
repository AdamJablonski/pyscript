import random
import sys

from js import document
from pyodide.ffi import create_proxy

status = document.querySelector("#status")
button = document.querySelector("#roll")
result = document.querySelector("#result")


def roll(event=None):
    value = random.randint(1, 6)
    result.textContent = f"You rolled {value} {'🎉' if value == 6 else ''}"
    print("rolled", value)


button.addEventListener("click", create_proxy(roll))
button.disabled = False
status.textContent = f"Python {sys.version.split()[0]} is ready."
print("App started")
