"""Helpers used by main.py. Project modules can be imported like any other module."""


def speed_kmh(distance_km, minutes):
    return distance_km / (minutes / 60)


def describe(series):
    return {
        "Average": f"{series.mean():.0f} min",
        "Fastest": f"{series.min():.0f} min",
        "Slowest": f"{series.max():.0f} min",
    }
