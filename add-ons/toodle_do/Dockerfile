ARG BACKEND_IMAGE=ghcr.io/jaburges/toodle-do:latest
FROM ${BACKEND_IMAGE}

# Only option loading and preparation of Supervisor's bind mount run as root.
USER root
COPY run.py /usr/local/bin/toodle-ha.py
CMD ["python", "-I", "/usr/local/bin/toodle-ha.py"]
