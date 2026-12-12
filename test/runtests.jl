using Arrow
using Aqua
using Markdown
using MixedModelsDatasets
using Test

@testset "Aqua" begin
    Aqua.test_all(MixedModelsDatasets)
end

@testset "datasets" begin
    @test length(datasets()) == 28

    @testset "$(ds) loadable" for ds in datasets()
        @test dataset(ds) isa Arrow.Table
        @test dataset(Symbol(titlecase(ds))) isa Arrow.Table
    end

    @test_throws ArgumentError dataset("This is not a Dataset")
end

@testset "download_all" begin
    # simulate a fresh session, where the registry has not been loaded yet
    empty!(MixedModelsDatasets.DATASETS)
    empty!(MixedModelsDatasets.CACHED_DATASETS)
    MixedModelsDatasets.download_all()
    @test datasets(; downloaded=true) == datasets()
end

@testset "ml1m from GroupLens" begin
    original_cache = MixedModelsDatasets.CACHE[]
    original_entry = MixedModelsDatasets.DATASETS["ml1m"]
    try
        mktempdir() do dir
            # force a download, without touching the real cache
            MixedModelsDatasets.CACHE[] = dir

            @testset "checksum mismatch" begin
                delete!(MixedModelsDatasets.CACHED_DATASETS, "ml1m")
                MixedModelsDatasets.DATASETS["ml1m"] = merge(original_entry,
                                                             (; sha2="0"^64))
                @test_throws "checksum" dataset(:ml1m)
                @test isempty(readdir(dir))
                @test "ml1m" ∉ datasets(; downloaded=true)
                MixedModelsDatasets.DATASETS["ml1m"] = original_entry
            end

            @testset "download and conversion" begin
                ml1m = dataset(:ml1m)
                @test propertynames(ml1m) == [:G, :H, :Y]
                @test length(ml1m.Y) == 1_000_209
                @test eltype(ml1m.G) == eltype(ml1m.H) == String
                @test eltype(ml1m.Y) == Int8
                @test length(unique(ml1m.G)) == 6040
                @test length(unique(ml1m.H)) == 3706
                @test extrema(ml1m.Y) == (1, 5)
                # padding and order
                @test first(ml1m.G, 2) == ["0001", "0001"]
                @test first(ml1m.H, 2) == ["1193", "0661"]
                @test first(ml1m.Y, 2) == [5, 3]
                # only the converted file should be left behind
                @test length(readdir(dir)) == 1
            end

            @testset "cached" begin
                delete!(MixedModelsDatasets.CACHED_DATASETS, "ml1m")
                @test_logs dataset(:ml1m)
            end

            @testset "invalid archive" begin
                archive = joinpath(dir, "invalid.zip")
                write(archive, "this is not a zip archive")
                converted = joinpath(dir, "invalid.arrow")
                @test_throws "Failed to extract" MixedModelsDatasets._convert_ml1m(archive,
                                                                                   converted)
                @test !isfile(converted)
            end
        end
    finally
        MixedModelsDatasets.CACHE[] = original_cache
        MixedModelsDatasets.DATASETS["ml1m"] = original_entry
        delete!(MixedModelsDatasets.CACHED_DATASETS, "ml1m")
    end
end

@testset "description" begin
    @testset "$(ds) described" for ds in datasets()
        @test description(ds) isa Markdown.MD
        @test description(Symbol(titlecase(ds))) isa Markdown.MD
    end

    @test_throws ArgumentError description("This is not a Dataset")
end
