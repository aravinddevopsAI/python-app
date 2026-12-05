FROM python:3.13-alpine3.23

COPY requirements.txt .

RUN pip install -r /requirements.txt

COPY src /src

CMD ["python", "/src/app.py"]