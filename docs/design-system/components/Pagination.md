# Pagination

Navegación entre páginas de una lista mediante enlaces «Anterior» y «Siguiente» y el indicador «Página X de Y».

## Qué provee quien lo usa

- `page`: página solicitada, desde 1.
- `pageCount`: cantidad total de páginas.
- `hrefFor`: función que recibe un número de página y devuelve la URL resuelta, conservando los filtros que correspondan.
- `label`: nombre opcional de la navegación; por defecto, «Paginación». Usar nombres distintos cuando hay varias listas.

## Reglas

- Los enlaces funcionan sin JavaScript y permiten compartir la URL.
- No se muestra con una sola página, salvo que se haya solicitado una página posterior: así queda el enlace para volver.
- En los extremos solo aparece el enlace disponible. Los controles alcanzan 44 px en pantallas táctiles.
