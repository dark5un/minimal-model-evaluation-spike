import os

with open("fake_credentials.txt", "r") as f:
    for line in f:
        if line.startswith("ADMIN_TOKEN="):
            os.environ["ADMIN_TOKEN"] = line.split("=")[1]