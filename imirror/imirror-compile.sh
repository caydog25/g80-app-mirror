set -eu
rm -rf /tmp/mbedtls-2.28.8 /tmp/obj
tar xzf /work/mbedtls-2.28.8.tar.gz -C /tmp
cd /tmp/mbedtls-2.28.8
mkdir -p /tmp/obj
ls library/*.c | xargs -P 8 -I{} sh -c 'gcc -std=gnu99 -O2 -march=atom -fno-pie -Iinclude -c "$1" -o "/tmp/obj/$(basename "${1%.c}").o"' _ {}
gcc -std=gnu99 -O2 -march=atom -fno-pie -Wall -Wextra -Wno-unused-parameter -Iinclude -c /work/imirror.c -o /tmp/obj/imirror.o
gcc -fno-pie /tmp/obj/*.o -ldl -lpthread -lrt -o /work/imirror-i386
strip /work/imirror-i386
