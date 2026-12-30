# Helper para conectar ao Garage (S3) via túnel SSH automático no Windows

garage_port_open <- function(port = as.integer(Sys.getenv("GARAGE_LOCAL_PORT", "3900")),
                             host = "127.0.0.1") {
  con <- tryCatch(
    suppressWarnings(socketConnection(host = host, port = port, blocking = TRUE, open = "r+", timeout = 1)),
    error = function(e) NULL
  )
  if (!is.null(con)) {
    close(con)
    return(TRUE)
  }
  FALSE
}

with_garage_tunnel <- function(expr,
                               ssh_host = Sys.getenv("GARAGE_SSH_HOST"),
                               ssh_port = Sys.getenv("GARAGE_SSH_PORT", "22"),
                               ssh_pass = Sys.getenv("GARAGE_SSH_PASS", ""),
                               local_port = as.integer(Sys.getenv("GARAGE_LOCAL_PORT", "3900")),
                               remote_port = as.integer(Sys.getenv("GARAGE_REMOTE_PORT", "3900")),
                               timeout_sec = 8,
                               allow_offline = TRUE) {
  proc <- NULL
  if (!garage_port_open(local_port)) {
    if (!nzchar(ssh_host)) {
      msg <- "GARAGE_SSH_HOST não definido no .Renviron."
      if (isTRUE(allow_offline)) {
        warning(msg, " Executando em modo local/offline sem sincronização com o Garage.")
        return(force(expr))
      }
      stop(msg)
    }
    
    tunnel_err <- NULL
    tryCatch({
      if (nzchar(ssh_pass)) {
        # Usa plink.exe (PuTTY) para autenticar com senha do .Renviron
        cmd <- "plink"
        args <- c(
          "-batch",
          "-N",
          "-P", as.character(ssh_port),
          "-pw", ssh_pass,
          "-L", sprintf("%d:127.0.0.1:%d", local_port, remote_port),
          ssh_host
        )
      } else {
        # Fallback padrão com chave SSH
        cmd <- "ssh"
        args <- c(
          "-N",
          "-p", as.character(ssh_port),
          "-o", "ExitOnForwardFailure=yes",
          "-o", "BatchMode=yes",
          "-L", sprintf("%d:127.0.0.1:%d", local_port, remote_port),
          ssh_host
        )
      }
      
      proc <- processx::process$new(
        command = cmd,
        args = args,
        stdout = "|",
        stderr = "|"
      )
      on.exit({
        if (!is.null(proc) && proc$is_alive()) proc$kill()
      }, add = TRUE)
      
      deadline <- Sys.time() + timeout_sec
      while (!garage_port_open(local_port)) {
        if (!proc$is_alive()) {
          err <- paste(proc$read_all_error_lines(), collapse = "\n")
          stop("Túnel SSH falhou ao iniciar:\n", err)
        }
        if (Sys.time() > deadline) {
          stop("Timeout aguardando túnel SSH na porta ", local_port)
        }
        Sys.sleep(0.15)
      }
    }, error = function(e) {
      tunnel_err <<- conditionMessage(e)
    })
    
    if (!is.null(tunnel_err)) {
      if (!is.null(proc) && proc$is_alive()) proc$kill()
      proc <- NULL
      if (isTRUE(allow_offline)) {
        warning("Garage indisponível (", tunnel_err, "). Executando em modo local/offline.")
        return(force(expr))
      }
      stop(tunnel_err)
    }
  }
  
  force(expr)
}

garage_s3 <- function(local_port = as.integer(Sys.getenv("GARAGE_LOCAL_PORT", "3900"))) {
  key <- Sys.getenv("AWS_AURORA_KEY_ID")
  sec <- Sys.getenv("AWS_AURORA_ACCESS_KEY")
  if (!nzchar(key) || !nzchar(sec)) {
    stop("AWS_AURORA_KEY_ID / AWS_AURORA_ACCESS_KEY não encontradas no ambiente.")
  }
  
  paws.storage::s3(config = list(
    credentials = list(
      creds = list(access_key_id = key, secret_access_key = sec)
    ),
    endpoint = sprintf("http://127.0.0.1:%d", local_port),
    region = "garage",
    s3_force_path_style = TRUE
  ))
}

# Lista objetos (com paginação automática > 1.000 itens)
s3_list <- function(prefix = "", bucket = "dados", s3 = garage_s3()) {
  token <- NULL
  out <- list()
  repeat {
    res <- s3$list_objects_v2(Bucket = bucket, Prefix = prefix, ContinuationToken = token)
    if (length(res$Contents) > 0) {
      out <- c(out, lapply(res$Contents, function(x) {
        data.frame(
          key = x$Key,
          size_mb = round(as.numeric(x$Size) / 1024^2, 3),
          last_modified = as.character(x$LastModified),
          stringsAsFactors = FALSE
        )
      }))
    }
    if (!isTRUE(res$IsTruncated)) break
    token <- res$NextContinuationToken
  }
  if (length(out) == 0) return(data.frame(key = character(), size_mb = numeric(), last_modified = character()))
  do.call(rbind, out)
}

# Download para caminho local
s3_get_file <- function(key, local_path, bucket = "dados", s3 = garage_s3()) {
  dir.create(dirname(local_path), recursive = TRUE, showWarnings = FALSE)
  res <- s3$get_object(Bucket = bucket, Key = key)
  writeBin(res$Body, local_path)
  invisible(local_path)
}

# Upload (usa multipart automático acima de 50 MB)
s3_put_file <- function(local_path, key, bucket = "dados", s3 = garage_s3(), part_mb = 32L) {
  stopifnot(file.exists(local_path))
  fsize <- file.info(local_path)$size
  
  if (fsize <= 50 * 1024^2) {
    body <- readBin(local_path, what = "raw", n = fsize)
    s3$put_object(Bucket = bucket, Key = key, Body = body)
    return(invisible(key))
  }
  
  mpu <- s3$create_multipart_upload(Bucket = bucket, Key = key)
  upload_id <- mpu$UploadId
  on.exit({
    if (!is.null(upload_id)) {
      try(s3$abort_multipart_upload(Bucket = bucket, Key = key, UploadId = upload_id), silent = TRUE)
    }
  }, add = TRUE)
  
  con <- file(local_path, "rb")
  on.exit(close(con), add = TRUE)
  
  part_bytes <- part_mb * 1024^2
  parts <- list()
  part_num <- 1L
  
  repeat {
    buf <- readBin(con, what = "raw", n = part_bytes)
    if (length(buf) == 0L) break
    up <- s3$upload_part(
      Bucket = bucket,
      Key = key,
      PartNumber = part_num,
      UploadId = upload_id,
      Body = buf
    )
    parts[[part_num]] <- list(ETag = up$ETag, PartNumber = part_num)
    part_num <- part_num + 1L
  }
  
  s3$complete_multipart_upload(
    Bucket = bucket,
    Key = key,
    UploadId = upload_id,
    MultipartUpload = list(Parts = parts)
  )
  upload_id <- NULL
  invisible(key)
}

# Remove objeto no Garage (útil para limpeza de testes)
s3_delete <- function(key, bucket = "dados", s3 = garage_s3()) {
  s3$delete_object(Bucket = bucket, Key = key)
  invisible(key)
}

# Converte caminho local (Windows C:/dados/... ou Linux /srv/dados...) para chave S3 no bucket "dados"
local_to_s3_key <- function(local_path) {
  norm <- gsub("\\\\", "/", as.character(local_path))
  norm <- gsub("/+", "/", norm)
  
  # Ordem importa: prefixos mais específicos ("dados brutos/...") antes dos genéricos
  rules <- list(
    list(pattern = "^[A-Za-z]:/dados/dados brutos/aurora/", replace = "raw/aurora/"),
    list(pattern = "^[A-Za-z]:/dados/dados brutos/gdrive/", replace = "raw/gdrive/"),
    list(pattern = "^[A-Za-z]:/dados/aurora/",              replace = "aurora/"),
    list(pattern = "^[A-Za-z]:/dados/mulungu/",             replace = "mulungu/"),
    list(pattern = "^/srv/dados_brutos/aurora/",            replace = "raw/aurora/"),
    list(pattern = "^/srv/dados_brutos/gdrive/",            replace = "raw/gdrive/"),
    list(pattern = "^/srv/dados/aurora/",                   replace = "aurora/"),
    list(pattern = "^/srv/dados/mulungu/",                  replace = "mulungu/")
  )
  
  for (r in rules) {
    if (grepl(r$pattern, norm, ignore.case = TRUE)) {
      key <- sub(r$pattern, r$replace, norm, ignore.case = TRUE)
      return(sub("^/+", "", key))
    }
  }
  
  stop("Caminho local fora dos prefixos mapeados para o Garage: ", local_path)
}

# Aplica prefixo de homologação (shadow) apenas em escritas, quando definido
s3_apply_shadow_prefix <- function(key, shadow_prefix = Sys.getenv("GARAGE_SHADOW_PREFIX", "")) {
  sp <- trimws(gsub("\\\\", "/", shadow_prefix))
  sp <- sub("^/+", "", sub("/+$", "", sp))
  if (!nzchar(sp)) return(key)
  paste0(sp, "/", sub("^/+", "", key))
}

# Wrapper seguro de head_object: retorna exists = FALSE em 404 sem lançar erro
s3_head <- function(key, bucket = "dados", s3 = garage_s3()) {
  # paws.storage faz parse do header HTTP Last-Modified em inglês; em Windows PT-BR falha sem LC_TIME="C"
  old_loc <- Sys.getlocale("LC_TIME")
  if (!identical(old_loc, "C")) {
    Sys.setlocale("LC_TIME", "C")
    on.exit(Sys.setlocale("LC_TIME", old_loc), add = TRUE)
  }
  
  tryCatch({
    res <- s3$head_object(Bucket = bucket, Key = key)
    lm <- as.POSIXct(res$LastModified, tz = "UTC")
    attr(lm, "tzone") <- "UTC"
    list(
      exists = TRUE,
      last_modified_utc = lm,
      size = as.numeric(res$ContentLength),
      etag = as.character(res$ETag)
    )
  }, error = function(e) {
    msg <- conditionMessage(e)
    is_404 <- identical(e$status_code, 404L) ||
      identical(e$http_response$status_code, 404L) ||
      grepl("\\b404\\b|NotFound|NoSuchKey|Not Found", msg, ignore.case = TRUE)
    if (is_404) {
      return(list(
        exists = FALSE,
        last_modified_utc = as.POSIXct(NA, tz = "UTC"),
        size = NA_real_,
        etag = NA_character_
      ))
    }
    stop(e)
  })
}

# Regra Local-First: garante cópia local atualizada com fallback offline se já existir no disco
s3_ensure_local <- function(local_path,
                            key = local_to_s3_key(local_path),
                            bucket = "dados",
                            s3 = NULL,
                            tolerance_sec = 2) {
  exists_local <- file.exists(local_path)
  
  head_info <- tryCatch({
    if (is.null(s3)) s3 <- garage_s3()
    s3_head(key = key, bucket = bucket, s3 = s3)
  }, error = function(e) {
    if (exists_local) {
      warning(
        "Garage inacessível para '", key, "' (", conditionMessage(e),
        "). Usando cópia local sem validar atualização."
      )
      return(structure(list(offline_fallback = TRUE), class = "garage_offline"))
    }
    stop("Arquivo ausente localmente e Garage inacessível para '", key, "': ", conditionMessage(e))
  })
  
  if (inherits(head_info, "garage_offline")) {
    return(invisible(local_path))
  }
  
  if (!isTRUE(head_info$exists)) {
    if (exists_local) {
      warning("Objeto '", key, "' não encontrado no Garage; usando arquivo local existente.")
      return(invisible(local_path))
    }
    stop("Arquivo não encontrado localmente nem no Garage: ", local_path, " (key=", key, ")")
  }
  
  need_download <- !exists_local
  if (exists_local) {
    local_mtime_utc <- as.POSIXct(file.info(local_path)$mtime, tz = "UTC")
    diff_sec <- as.numeric(difftime(head_info$last_modified_utc, local_mtime_utc, units = "secs"))
    if (is.na(diff_sec) || diff_sec > tolerance_sec) {
      need_download <- TRUE
    }
  }
  
  if (need_download) {
    s3_get_file(key = key, local_path = local_path, bucket = bucket, s3 = s3)
    if (!is.na(head_info$last_modified_utc)) {
      Sys.setFileTime(local_path, head_info$last_modified_utc)
    }
  }
  
  invisible(local_path)
}

# Sincroniza arquivo local para o Garage (se ausente ou alterado) e alinha mtime local
s3_sync_up <- function(local_path,
                       key = local_to_s3_key(local_path),
                       bucket = "dados",
                       s3 = NULL,
                       part_mb = 32L,
                       tolerance_sec = 2,
                       shadow_prefix = Sys.getenv("GARAGE_SHADOW_PREFIX", ""),
                       allow_offline = TRUE) {
  stopifnot(file.exists(local_path))
  target_key <- s3_apply_shadow_prefix(key, shadow_prefix = shadow_prefix)
  
  sync_res <- tryCatch({
    if (is.null(s3)) s3 <- garage_s3()
    head_info <- s3_head(key = target_key, bucket = bucket, s3 = s3)
    finfo <- file.info(local_path)
    local_size <- as.numeric(finfo$size)
    local_mtime_utc <- as.POSIXct(finfo$mtime, tz = "UTC")
    
    need_upload <- !isTRUE(head_info$exists) ||
      is.na(head_info$size) ||
      local_size != head_info$size ||
      is.na(head_info$last_modified_utc) ||
      as.numeric(difftime(local_mtime_utc, head_info$last_modified_utc, units = "secs")) > tolerance_sec
    
    if (need_upload) {
      s3_put_file(local_path = local_path, key = target_key, bucket = bucket, s3 = s3, part_mb = part_mb)
      post_head <- s3_head(key = target_key, bucket = bucket, s3 = s3)
      if (isTRUE(post_head$exists) && !is.na(post_head$last_modified_utc)) {
        Sys.setFileTime(local_path, post_head$last_modified_utc)
      }
    }
    target_key
  }, error = function(e) {
    if (isTRUE(allow_offline)) {
      warning(
        "Garage inacessível para upload de '", target_key, "' (", conditionMessage(e),
        "). Arquivo salvo apenas localmente."
      )
      return(NULL)
    }
    stop(e)
  })
  
  invisible(sync_res)
}

# Verifica se um caminho pertence aos prefixos mapeados para o Garage
s3_is_mapped_path <- function(local_path) {
  norm <- gsub("\\\\", "/", as.character(local_path))
  grepl(
    "^(?:[A-Za-z]:/dados/(?:dados brutos/(?:aurora|gdrive)|aurora|mulungu)|/srv/(?:dados_brutos/(?:aurora|gdrive)|dados/(?:aurora|mulungu)))/",
    norm,
    ignore.case = TRUE
  )
}

# Wrapper seguro para garantir cópia local apenas quando o caminho é mapeado no Garage
s3_ensure_path <- function(local_path, allow_offline = TRUE) {
  if (!length(local_path) || is.na(local_path) || !nzchar(local_path)) return(invisible(local_path))
  if (!s3_is_mapped_path(local_path)) return(invisible(local_path))
  with_garage_tunnel({
    s3_ensure_local(local_path)
  }, allow_offline = allow_offline)
  invisible(local_path)
}

# Garante todo o conjunto de arquivos de um Shapefile (.shp, .dbf, .shx, .prj, .cpg)
s3_ensure_shapefile <- function(shp_path, allow_offline = TRUE) {
  if (!s3_is_mapped_path(shp_path)) return(invisible(shp_path))
  stem <- sub("\\.shp$", "", shp_path, ignore.case = TRUE)
  exts <- c(".shp", ".dbf", ".shx", ".prj", ".cpg")
  with_garage_tunnel({
    for (ext in exts) {
      f <- paste0(stem, ext)
      try(s3_ensure_local(f), silent = TRUE)
    }
  }, allow_offline = allow_offline)
  invisible(shp_path)
}

# Wrapper seguro para sincronizar saída (ou vetor de saídas) apenas quando mapeado no Garage
s3_sync_path <- function(local_paths, allow_offline = TRUE) {
  paths <- as.character(local_paths)
  paths <- paths[!is.na(paths) & nzchar(paths) & file.exists(paths) & vapply(paths, s3_is_mapped_path, logical(1))]
  if (length(paths) == 0L) return(invisible(NULL))
  with_garage_tunnel({
    for (p in paths) {
      s3_sync_up(p, allow_offline = allow_offline)
    }
  }, allow_offline = allow_offline)
  invisible(paths)
}

# Sincroniza arquivos modificados desde `since` nos diretórios mapeados (ideal para scripts com múltiplas saídas)
s3_sync_recent <- function(dirs, since, allow_offline = TRUE) {
  dirs <- unique(as.character(dirs))
  dirs <- dirs[!is.na(dirs) & nzchar(dirs) & dir.exists(dirs)]
  if (length(dirs) == 0L) return(invisible(NULL))
  
  all_files <- unlist(lapply(dirs, function(d) {
    list.files(d, recursive = TRUE, full.names = TRUE)
  }), use.names = FALSE)
  if (length(all_files) == 0L) return(invisible(NULL))
  
  # Ignora arquivos temporários/locks (SQLite WAL/SHM, Office ~$)
  all_files <- all_files[!grepl("(-wal|-shm|\\.tmp|~\\$)$", basename(all_files), ignore.case = TRUE)]
  if (length(all_files) == 0L) return(invisible(NULL))
  
  mtimes <- file.info(all_files)$mtime
  changed <- all_files[!is.na(mtimes) & mtimes >= (since - 1)]
  if (length(changed) == 0L) return(invisible(NULL))
  
  s3_sync_path(changed, allow_offline = allow_offline)
}