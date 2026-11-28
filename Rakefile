# frozen_string_literal: true

PROTO_SETS = %w[source1 source2].freeze

desc "Generate Ruby protobuf classes into generated_proto/{source1,source2}/"
task :proto

PROTO_SETS.each do |set|
  protos = FileList["proto/#{set}/*.proto"]
  outputs = protos.pathmap("generated_proto/#{set}/%n_pb.rb")

  directory "generated_proto/#{set}"
  outputs.each do |out|
    file out => [*protos, "generated_proto/#{set}"] do
      Dir.chdir("proto/#{set}") do
        sh "protoc", "-I.", "--ruby_out=../../generated_proto/#{set}", *protos.pathmap("%f")
      end
    end
  end
  task proto: outputs
end

desc "Strip undefined custom options from proto/source2 (after updating them)"
task :sanitize_source2 do
  ruby "proto/source2/sanitize.rb", *FileList["proto/source2/*.proto"]
end

desc "Remove generated protobuf code"
task :clean do
  rm_f FileList["generated_proto/*/*_pb.rb"]
end

# Each test file runs in its own process: the Source 1 and Source 2 proto
# sets define the same message names and cannot be loaded together.
desc "Run tests"
task test: :proto do
  FileList["test/*_test.rb"].each { |f| ruby "-Ilib", f }
end

task default: :proto
