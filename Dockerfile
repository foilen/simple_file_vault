FROM ubuntu:26.04

COPY build/native/nativeCompile/simple_file_vault /app/simple_file_vault

EXPOSE 8080

ENTRYPOINT ["/app/simple_file_vault"]
