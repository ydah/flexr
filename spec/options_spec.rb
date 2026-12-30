# frozen_string_literal: true

RSpec.describe Flexr::Options do
  it "has valid defaults" do
    options = described_class.default
    expect(options.validate!).to equal(options)
    expect(options.to_h.compact).to eq(
      backend: :table, token_kind: :array, accel: :auto, standalone: false, table_compression: :rows, table_format: :packed,
      max_dfa_states: 100_000, warn_level: :default, warn_as_error: false, color: :auto, format: :human, overrides: {}
    )
  end

  {
    backend: [%i[table direct firstmatch auto], :fast],
    token_kind: [%i[array struct yield], :hash],
    accel: [%i[auto strscan regexp none], :simd],
    table_compression: [%i[none rows full], :gzip],
    table_format: [%i[literal packed], :json],
    warn_level: [%i[all default none], :some],
    color: [%i[auto always never], true],
    format: [%i[human json lrama markdown github], :xml],
    import_format: [[nil, :oedipus_lex], :lex],
    target: [[nil, "3.0", "js"], "c"],
    max_dfa_states: [[1, 5], 0]
  }.each do |name, (allowed, unsupported)|
    it "validates #{name}" do
      allowed.each { |value| expect(described_class.default.tap { |options| options[name] = value }.validate![name]).to eq(value) }
      label = { import_format: "import format" }.fetch(name, name)
      [unsupported, "1"].each do |value|
        options = described_class.default.tap { |copy| copy[name] = value }
        supported = " (supported: #{allowed.join(', ')})" unless %i[import_format target max_dfa_states].include?(name)
        expect { options.validate! }.to raise_error(ArgumentError, "unsupported #{label}: #{value.inspect}#{supported}")
      end
    end
  end

  it "gives a generator the values that were set, the color, and the warning mode" do
    options = described_class.new(color: :never, warn_as_error: true)
    expect(options.generator_options).to eq(color: :never, warn_as_error: true)
    options.set(:backend, :direct)
    options.set(:accel, :none)
    expect(options.to_h.slice(:backend, :accel)).to eq(backend: :direct, accel: :none)
    expect(options.generator_options).to eq(color: :never, warn_as_error: true, backend: :direct, accel: :none)
  end
end
