require "test_helper"

# Regression test: a bare `import "x"` in application.js with no matching
# pin in config/importmap.rb breaks module resolution for the whole
# `application` bundle in the browser, which a Node-based test suite can't
# otherwise detect. Parses application.js and importmap.rb directly instead.
class ImportmapPinsTest < ActiveSupport::TestCase
  APPLICATION_JS = Rails.root.join("app/javascript/application.js")

  # Captures the last quoted string on an `import` line (bare or named/default).
  IMPORT_SPECIFIER_REGEX = /\bimport\b[^'"]*['"]([^'"]+)['"]/

  setup do
    @importmap = Rails.application.importmap
    # Reuses importmap-rails' own resolution of `pin` + `pin_all_from` into a
    # flat specifier => MappedFile map, instead of reimplementing it here.
    @pinned = @importmap.send(:expanded_packages_and_directories)
  end

  def specifiers_imported_by(file)
    File.readlines(file).filter_map { |line| IMPORT_SPECIFIER_REGEX.match(line)&.captures&.first }
  end

  test "every bare import in application.js has a matching importmap pin" do
    specifiers = specifiers_imported_by(APPLICATION_JS)
    assert_not_empty specifiers, "sanity check: expected to find import statements in application.js"

    missing = specifiers.reject { |specifier| @pinned.key?(specifier) }

    assert_empty missing,
      "These specifiers are imported by application.js but have no matching pin (or pin_all_from " \
      "coverage) in config/importmap.rb: #{missing.join(', ')}"
  end

  test "every pin that application.js depends on resolves to a real asset file" do
    specifiers = specifiers_imported_by(APPLICATION_JS)

    missing = specifiers.filter_map do |specifier|
      mapped_file = @pinned[specifier]
      next unless mapped_file # already reported by the previous test

      path = mapped_file.path
      next if path.start_with?("http://", "https://")

      "#{specifier} -> #{path}" unless Rails.application.assets.load_path.find(path)
    end

    assert_empty missing,
      "These pins used by application.js point to files that don't exist on the asset load path " \
      "(app/javascript, vendor/javascript, or an engine's app/assets): #{missing.join(', ')}"
  end
end
