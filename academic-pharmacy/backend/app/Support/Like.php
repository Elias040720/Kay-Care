<?php

namespace App\Support;

use Illuminate\Database\Eloquent\Builder;

/**
 * Búsqueda LIKE segura y portable (PostgreSQL / SQLite).
 *
 * Los comodines del usuario (% y _) se escapan para que se busquen como
 * texto literal. Se usa «!» como carácter de escape porque la barra
 * invertida dentro de un literal SQL confunde al analizador de
 * parámetros de PDO pgsql.
 *
 * Insensible a tildes y a la ñ: «termometro» encuentra «Termómetro» y
 * «panal» encuentra «pañal». Se pliegan igual el término (en PHP) y la
 * columna (con REPLACE, que existe en ambos motores y no requiere la
 * extensión unaccent).
 */
final class Like
{
    /** Pares acento → letra base, en minúscula y mayúscula (LOWER de SQLite solo cubre ASCII). */
    private const FOLD = [
        'á' => 'a', 'é' => 'e', 'í' => 'i', 'ó' => 'o', 'ú' => 'u', 'ü' => 'u', 'ñ' => 'n',
        'Á' => 'a', 'É' => 'e', 'Í' => 'i', 'Ó' => 'o', 'Ú' => 'u', 'Ü' => 'u', 'Ñ' => 'n',
    ];

    public static function fold(string $text): string
    {
        return strtr(mb_strtolower($text), self::FOLD);
    }

    public static function pattern(string $term): string
    {
        return '%'.str_replace(['!', '%', '_'], ['!!', '!%', '!_'], self::fold(trim($term))).'%';
    }

    /** Expresión SQL con la columna en minúscula y sin tildes. */
    public static function foldedColumn(string $column): string
    {
        $sql = "LOWER({$column})";
        foreach (self::FOLD as $from => $to) {
            $sql = "REPLACE({$sql}, '{$from}', '{$to}')";
        }

        return $sql;
    }

    /** @param list<string> $columns  nombres de columna fijos (nunca entrada del usuario) */
    public static function anyColumn(Builder $query, array $columns, string $term): Builder
    {
        $pattern = self::pattern($term);

        return $query->where(function (Builder $w) use ($columns, $pattern) {
            foreach ($columns as $column) {
                $w->orWhereRaw(self::foldedColumn($column)." LIKE ? ESCAPE '!'", [$pattern]);
            }
        });
    }
}
