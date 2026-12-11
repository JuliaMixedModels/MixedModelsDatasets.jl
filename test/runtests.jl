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

@testset "description" begin
    @testset "$(ds) described" for ds in datasets()
        @test description(ds) isa Markdown.MD
        @test description(Symbol(titlecase(ds))) isa Markdown.MD
    end

    @test_throws ArgumentError description("This is not a Dataset")
end
