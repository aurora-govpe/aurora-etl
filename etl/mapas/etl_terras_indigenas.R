# bibliotecas ----
# devtools::install_github("StrategicProjects/condepe-r")
library(condepe)
library(sf)

terras_indigenas <- condepe_layer("terras_indigenas")   

terras_indigenas %>%
  st_write("C:/dados/aurora/geojson/terras_indigenas.geojson", delete_dsn = TRUE)

rodovias <- condepe_roads()

plot(rodovias["tipo"])

rodovias %>%
  st_write("C:/dados/aurora/geojson/rodovias_pernambuco.geojson", delete_dsn = TRUE)

