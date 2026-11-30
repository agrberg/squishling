# frozen_string_literal: true

RSpec.describe Squishling::Repairs::Tools do
  def tool(name) = described_class.fetch(name)

  def deep_freeze(value)
    case value
    when Hash then value.each { |key, item| deep_freeze(key) && deep_freeze(item) }
    when Array then value.each { |item| deep_freeze(item) }
    end
    value.freeze
  end

  it "has the five built-in tools, and no way to add one" do
    expect(described_class.names).to contain_exactly(:rename, :move, :to_i, :to_f, :to_s)
    expect(described_class).not_to respond_to(:add_tool)
    expect(tool(:rename).target).to eq(:input)
    expect(tool(:to_i).target).to eq(:output)
  end

  describe "rename" do
    def rename(inputs, **args) = tool(:rename).apply(inputs, input: "document", path: [], **args)

    it "renames a key and keeps its type" do
      expect(rename({ document: { items: 1 } }, from: "items", to: "lines")).to eq({ document: { lines: 1 } })
      expect(rename({ "document" => { "items" => 1 } }, from: "items",
        to: "lines")).to eq({ "document" => { "lines" => 1 } })
    end

    it "reaches into nested hashes and every element of an array" do
      inputs = { document: { "rows" => [{ "cost" => 1 }, { "cost" => 2 }] } }

      renamed = tool(:rename).apply(inputs, input: "document", path: %w[rows *], from: "cost", to: "price")

      expect(renamed).to eq({ document: { "rows" => [{ "price" => 1 }, { "price" => 2 }] } })
    end

    it "leaves a path that runs through a scalar alone" do
      inputs = deep_freeze({ document: { "a" => 1 } })

      expect(tool(:rename).apply(inputs, input: "document", path: %w[a b], from: "x", to: "y")).to equal(inputs)
    end

    it "never overwrites a key, and returns the same object when nothing changes" do
      inputs = deep_freeze({ document: { "items" => 1, "lines" => 2 } })

      expect(rename(inputs, from: "items", to: "lines")).to equal(inputs)
      expect(rename(inputs, from: "missing", to: "other")).to equal(inputs)
      expect(tool(:rename).apply(inputs, input: "other", path: [], from: "items", to: "x")).to equal(inputs)
    end

    it "does not change what it is given" do
      inputs = deep_freeze({ document: { "items" => 1 } })

      expect { rename(inputs, from: "items", to: "lines") }.not_to raise_error
    end
  end

  describe "move" do
    def move(inputs, from:, to:) = tool(:move).apply(inputs, input: "document", from:, to:)

    it "moves a value to another path" do
      inputs = { document: { "vendor" => { "id" => 7 }, "header" => {} } }

      expect(move(inputs, from: %w[vendor id], to: %w[header vendor_id]))
        .to eq({ document: { "vendor" => {}, "header" => { "vendor_id" => 7 } } })
    end

    it "moves a value inside each element of an array" do
      inputs = { document: { "rows" => [{ "a" => 1, "meta" => {} }, { "a" => 2, "meta" => {} }] } }

      expect(move(inputs, from: %w[rows * a], to: %w[rows * meta a]))
        .to eq({ document: { "rows" => [{ "meta" => { "a" => 1 } }, { "meta" => { "a" => 2 } }] } })
    end

    it "never overwrites, and creates no parent" do
      overwrite = deep_freeze({ document: { "a" => 1, "b" => 2 } })
      no_parent = deep_freeze({ document: { "a" => 1 } })

      expect(move(overwrite, from: %w[a], to: %w[b])).to equal(overwrite)
      expect(move(no_parent, from: %w[a], to: %w[missing a])).to equal(no_parent)
    end

    it "accepts a * only when both paths share the prefix up to their last *" do
      names = [:document]
      valid = ->(from, to) { tool(:move).parse({ "input" => "document", "from" => from, "to" => to }, names) }

      expect(valid.call(%w[rows * a], %w[rows * b])).not_to be_nil
      expect(valid.call(%w[rows * a], %w[other * a])).to be_nil
      expect(valid.call(%w[rows a], %w[rows * a])).to be_nil
      expect(valid.call(%w[a], %w[a b])).to be_nil
      expect(valid.call(%w[a], %w[a])).to be_nil
    end
  end

  describe "the conversions" do
    def convert(name, value) = tool(name).apply({ "n" => value }, path: ["n"])["n"]

    it "to_i changes only a strict whole number or a Float with no fraction" do
      expect(convert(:to_i, "12")).to eq(12)
      expect(convert(:to_i, 12.0)).to eq(12)
      expect([convert(:to_i, "abc"), convert(:to_i, "1.5"), convert(:to_i, 1.5), convert(:to_i, nil)])
        .to eq(["abc", "1.5", 1.5, nil])
    end

    it "to_f changes only a String that is a finite number, or an Integer" do
      expect(convert(:to_f, "1.5")).to eq(1.5)
      expect(convert(:to_f, 2)).to eq(2.0)
      expect([convert(:to_f, "abc"), convert(:to_f, "NaN"), convert(:to_f, nil)]).to eq(["abc", "NaN", nil])
    end

    it "to_s changes only a number, true, false, or a Symbol" do
      expect([convert(:to_s, 12), convert(:to_s, true), convert(:to_s, :a), convert(:to_s, 1.5)])
        .to eq(%w[12 true a 1.5])
      expect(convert(:to_s, nil)).to be_nil
      expect(convert(:to_s, { "a" => 1 })).to eq({ "a" => 1 })
    end

    it "reads only plain decimal Strings, and converts without loss" do
      expect([convert(:to_i, "1_000"), convert(:to_i, " 12 "), convert(:to_f, "0x1A"), convert(:to_f, "1_0")])
        .to eq(["1_000", " 12 ", "0x1A", "1_0"])
      expect(convert(:to_f, "1e3")).to eq(1000.0)
      expect(convert(:to_f, 10**400)).to eq(10**400)
      expect(convert(:to_f, (2**60) + 1)).to eq((2**60) + 1)
      expect(convert(:to_f, "1e400")).to eq("1e400")
    end

    it "returns the same object when nothing changes, and reaches into every element of an array" do
      value = deep_freeze({ "rows" => [{ "n" => "1" }, { "n" => "x" }] })

      expect(tool(:to_i).apply(value, path: %w[rows * n])).to eq({ "rows" => [{ "n" => 1 }, { "n" => "x" }] })
      expect(tool(:to_i).apply(deep_freeze({ "n" => "x" }), path: ["n"])).to eq({ "n" => "x" })
    end
  end

  describe "#parse" do
    it "returns arguments that nothing can change" do
      args = tool(:rename).parse({ "input" => "document", "path" => ["a"], "from" => "a", "to" => "b" }, [:document])

      expect(args).to be_frozen
      expect(args[:path]).to be_frozen
      expect(args[:from]).to be_frozen
    end

    it "takes exactly the tool's arguments, valid for it" do
      names = [:document]

      expect(tool(:rename).parse({ "input" => "document", "path" => [], "from" => "a", "to" => "b" }, names))
        .to eq({ input: "document", path: [], from: "a", to: "b" })
      expect(tool(:rename).parse({ "input" => "other", "path" => [], "from" => "a", "to" => "b" }, names)).to be_nil
      expect(tool(:rename).parse({ "input" => "document", "path" => [], "from" => "a" }, names)).to be_nil
      expect(tool(:rename).parse({ "input" => "document", "path" => "x", "from" => "a", "to" => "b" }, names)).to be_nil
      expect(tool(:rename).parse({ "input" => "document", "path" => [], "from" => "a", "to" => "a" }, names)).to be_nil
      expect(tool(:to_i).parse({ "path" => [] }, names)).to be_nil
      expect(tool(:to_i).parse({ "path" => %w[a b c d e f g] }, names)).to be_nil
    end
  end
end
