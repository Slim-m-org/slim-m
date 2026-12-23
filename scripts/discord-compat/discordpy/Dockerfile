# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
FROM python:3.13-alpine
WORKDIR /bot
COPY requirements.txt ./
RUN pip install --no-cache-dir --only-binary :all: --require-hashes -r requirements.txt
COPY *.py ./
USER nobody
CMD ["python", "-u", "bot.py"]
