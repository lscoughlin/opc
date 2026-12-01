ARG BASE_IMAGE
FROM ${BASE_IMAGE}

COPY runtime-package/ /opt/opc/
USER 10001:10001
ENTRYPOINT ["/opt/opc/bin/opc-mcp"]
CMD ["--config", "/etc/opc/runtime.json", "--transport", "http"]
