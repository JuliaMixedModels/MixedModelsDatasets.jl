"""
    _RETRY_DELAY_SECONDS

Retry intervals for a failed download.
"""
const _RETRY_DELAY_SECONDS = Float64[1, 2, 5, 10]

function _retry_check(state, e)
    retry = e isa Downloads.RequestError
    retry &&
        @warn "Dataset download failed; retrying in $(_RETRY_DELAY_SECONDS[state - 1]) seconds" exception = e
    return (state, retry)
end

const _download_with_retry = Base.retry(Downloads.download; delays=_RETRY_DELAY_SECONDS,
                                        check=_retry_check)

"""
    _download(nm::AbstractString; info=true)

Return the local cache path for dataset `nm`, downloading it (and verifying
its SHA-256 checksum) if it is not already cached or the cached file's
checksum no longer matches. A download that fails with a network error is
retried once. Set `info=false` to suppress the `@info` log messages.
"""
function _download(nm::AbstractString; info=true)
    nm = lowercase(nm)
    @debug "" CACHED_DATASETS
    return get!(CACHED_DATASETS, nm) do
        nm in keys(DATASETS) ||
            throw(ArgumentError("Dataset \"$nm\" is not available.\nUse MixedModels.datasets() for available names."))
        ds = DATASETS[nm]
        ds.project == "grouplens" && return _download_grouplens(ds; info)
        path = joinpath(CACHE[], nm * ".arrow")
        @debug "Expected: $(ds.sha2)"
        if isfile(path)
            checksum = bytes2hex(open(sha2_256, path))
            @debug "Cached  : $(checksum)"
        else
            checksum = ""
        end
        if ds.sha2 != checksum
            info && @info "Downloading dataset..."
            url = string("https://osf.io/", ds.filename, "/download?version=", ds.version)
            _download_with_retry(url, path)
            checksum = bytes2hex(open(sha2_256, path))
            if ds.sha2 != checksum
                @debug "Received: $(checksum)"
                error("Downloaded file failed checksum verification.")
            end
            info && @info "done"
        end

        return path
    end
end

"""
    _download_grouplens(ds; info=true)

Return the local cache path for the MovieLens 1M dataset described by the registry
entry `ds`, downloading it from GroupLens and converting it to Arrow if necessary.

The MovieLens 1M license does not permit redistribution, so the original zip archive
is downloaded and converted locally. The checksum in the registry is that of the archive,
because the bytes of the converted file can depend on the version of Arrow.jl. The checksum
is part of the name of the cached file so that a change in the archive invalidates the cache.
"""
function _download_grouplens(ds; info=true)
    path = joinpath(CACHE[], string(ds.dsname, "-", first(ds.sha2, 16), ".arrow"))
    isfile(path) && return path

    # use a subdirectory of the cache so that the final `mv` is within a single filesystem
    # and thus an interrupted conversion can't leave behind a partially written file
    mktempdir(CACHE[]) do dir
        archive = joinpath(dir, ds.filename)
        info && @info "Downloading dataset..."
        _download_bundled_ca(string("https://files.grouplens.org/datasets/movielens/",
                                    ds.filename), archive)
        checksum = bytes2hex(open(sha2_256, archive))
        if ds.sha2 != checksum
            @debug "Received: $(checksum)"
            error("Downloaded file failed checksum verification.")
        end
        converted = joinpath(dir, "converted.arrow")
        _convert_ml1m(archive, converted)
        mv(converted, path; force=true)
        info && @info "done"
        return nothing
    end

    return path
end

"""
    _convert_ml1m(archive, path)

Convert the ratings in the MovieLens 1M zip `archive` to an Arrow file at `path`.
"""
function _convert_ml1m(archive, path)
    # `ignorestatus` because the error for a failed process displays the full command, which
    # on some Julia versions includes all environment variables and thus potentially secrets
    cmd = ignorestatus(`$(p7zip()) e -so $archive ml-1m/ratings.dat`)
    buffer = IOBuffer()
    process = run(pipeline(cmd; stdout=buffer, stderr=devnull))
    ratings = take!(buffer)
    # 7-Zip does not treat a missing member as an error
    (process.exitcode == 0 && !isempty(ratings)) ||
        error("Failed to extract ratings from the MovieLens archive.")

    G = String[]
    H = String[]
    Y = Int8[]
    # each line has the form UserID::MovieID::Rating::Timestamp
    for line in eachline(IOBuffer(ratings))
        user, movie, rating = split(line, "::")
        push!(G, lpad(user, 4, '0'))
        push!(H, lpad(movie, 4, '0'))
        push!(Y, parse(Int8, rating))
    end
    Arrow.write(path, (; G=Arrow.DictEncode(G), H=Arrow.DictEncode(H), Y))
    return nothing
end

"""
    _download_bundled_ca(url, path)

Download `url` to `path`, falling back to the certificate authorities bundled with Julia if
the server's certificate can't be verified with the default (usually system) ones.

Not all systems trust the authority that issued the certificate used by GroupLens.
"""
function _download_bundled_ca(url, path)
    try
        return Downloads.download(url, path)
    catch e
        e isa Downloads.RequestError || rethrow()
        downloader = nothing
        if e.code == Downloads.Curl.CURLE_PEER_FAILED_VERIFICATION
            downloader = Downloads.Downloader()
            downloader.easy_hook = (easy, _) -> Downloads.Curl.setopt(easy,
                                                                      Downloads.Curl.CURLOPT_CAINFO,
                                                                      NetworkOptions.bundled_ca_roots())
        end
        return _download_with_retry(url, path; downloader)
    end
end

function _parse_datasets!(dict, path)
    isfile(path) || return dict
    data, headers = readdlm(path, ',', String;
                            header=true, skipblanks=true, comments=true)
    names = Symbol.(Tuple(headers))
    rows = NamedTuple{names}.(eachrow(data))
    for row in rows
        dict[row.dsname] = row
    end

    return dict
end

"""
    _parse_descriptions!(dict, path)

Populate `dict` with the per-dataset sections of the Markdown documentation
file at `path`, keyed by (lowercased) dataset name. Each `## name` heading
begins a new section, which runs until the next heading or end of file, with
the trailing horizontal-rule separator (`---`) removed.
"""
function _parse_descriptions!(dict, path)
    isfile(path) || return dict
    name = ""
    lines = String[]
    for line in eachline(path)
        m = match(r"^##[ \t]+(\S.*?)[ \t]*$", line)
        if m !== nothing
            _flush!(lines, dict, name)
            # headings escape special markdown characters (e.g. `elp\_ldt\_item`);
            # strip the backslashes to recover the actual dataset name
            name = lowercase(replace(m.captures[1], r"\\(.)" => s"\1"))
            lines = String[line]
        elseif !isempty(name)
            push!(lines, line)
        end
    end
    _flush!(lines, dict, name)
    return dict
end

"""
    _flush!(lines, dict, name)

Store the accumulated section `lines` in `dict` under `name`, joined into a
single string. Trailing blank lines and horizontal-rule separators (`---`) are
dropped first. A no-op when `name` is empty (i.e. before the first section
heading has been seen).
"""
function _flush!(lines::Vector{String}, dict::Dict{String,String}, name::String)
    if !isempty(name)
        while !isempty(lines) &&
              (isempty(strip(last(lines))) || strip(last(lines)) == "---")
            pop!(lines)
        end
        dict[name] = join(lines, '\n')
    end
    return nothing
end

# function hex(row)
#        Downloads.download(
#                           string("https://osf.io/", row.filename, "/download?version=", row.version),
#                            joinpath(CACHE[], lowercase(row.dsname) * ".arrow"))
#        bytes2hex(open(sha2_256,joinpath(CACHE[], lowercase(row.dsname) * ".arrow")))
# end
