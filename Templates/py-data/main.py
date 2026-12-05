import base64
import io
import warnings

import matplotlib

matplotlib.use("Agg")  # render to an image instead of a window
warnings.filterwarnings("ignore", category=matplotlib.MatplotlibDeprecationWarning)
import matplotlib.pyplot as plt
from matplotlib.patches import Patch
import pandas as pd
from js import document
from pyodide.http import pyfetch

import stats

# Project files are served next to index.html, so fetch them by relative path.
response = await pyfetch("data.csv")
df = pd.read_csv(io.StringIO(await response.string()), parse_dates=["date"])
df["speed"] = stats.speed_kmh(df["distance_km"], df["minutes"]).round(1)

# Summary cards
cards = document.querySelector("#summary")
for label, value in {**stats.describe(df["minutes"]), "Trips": str(len(df))}.items():
    card = document.createElement("div")
    card.className = "card"
    card.innerHTML = f"<b>{value}</b>{label}"
    cards.append(card)

# Chart: minutes per day, coloured by mode
fig, ax = plt.subplots(figsize=(6, 3.2), dpi=150)
colors = {"train": "#c2410c", "bike": "#0d9488", "bus": "#6366f1"}
ax.bar(df["date"].dt.strftime("%d %b"), df["minutes"], color=[colors.get(m, "gray") for m in df["mode"]])
ax.set_ylabel("minutes")
ax.set_ylim(0, df["minutes"].max() * 1.25)  # room for the legend
ax.tick_params(axis="x", labelrotation=60, labelsize=7)
ax.legend(handles=[Patch(color=c, label=m) for m, c in colors.items()], frameon=False, ncols=3, loc="upper left")
ax.spines[["top", "right"]].set_visible(False)
fig.tight_layout()

buffer = io.BytesIO()
fig.savefig(buffer, format="png")
chart = document.querySelector("#chart")
chart.src = "data:image/png;base64," + base64.b64encode(buffer.getvalue()).decode()
chart.hidden = False

# Average per mode as a table
by_mode = df.groupby("mode")[["minutes", "speed"]].mean().round(1).sort_values("minutes")
document.querySelector("#table").innerHTML = by_mode.reset_index().to_html(index=False, border=0)

document.querySelector("#status").textContent = f"pandas {pd.__version__} · {len(df)} trips from data.csv"
print(by_mode)
