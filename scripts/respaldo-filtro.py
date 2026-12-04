#!/usr/bin/env python3
"""Filtro de tubería del respaldo de producción (scripts/respaldo-produccion.sh).

Pasa stdin a stdout sin tocarlo y cuenta los bytes. Falla (salida 1) si el volcado tiene menos de `minimo` bytes:
un volcado vacío o cortado no es un respaldo. El contenido del volcado no se interpreta ni se imprime nunca.

uso: volcado | python3 -I scripts/respaldo-filtro.py <minimo-de-bytes> <archivo-donde-dejar-la-cuenta> | age ...
"""
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print("uso: respaldo-filtro.py <minimo-de-bytes> <archivo-con-la-cuenta>", file=sys.stderr)
        return 2
    try:
        minimo = int(sys.argv[1])
    except ValueError:
        print("el mínimo tiene que ser un entero", file=sys.stderr)
        return 2
    cuenta = 0
    entrada = sys.stdin.buffer
    salida = sys.stdout.buffer
    while True:
        trozo = entrada.read(1 << 20)
        if not trozo:
            break
        cuenta += len(trozo)
        salida.write(trozo)
    salida.flush()
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        f.write(f"{cuenta}\n")
    if cuenta < minimo:
        print(f"el volcado tiene {cuenta} bytes (mínimo {minimo}): se descarta", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
