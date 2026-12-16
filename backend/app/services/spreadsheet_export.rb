require "caxlsx"

# Scope and columns are chosen by the authorized caller. Strings, including identifiers, stay text.
class SpreadsheetExport
  MAX_ROWS = 1000
  class TooLarge < StandardError; end

  def self.build(records, title:, headers:, types: Array.new(headers.size, :string), widths: nil)
    records = records.first(MAX_ROWS + 1)
    raise TooLarge, "请将导出范围缩小至 #{MAX_ROWS} 条以内" if records.size > MAX_ROWS
    raise ArgumentError, "列数不一致" unless types.size == headers.size && (!widths || widths.size == headers.size)

    package = Axlsx::Package.new
    package.workbook.add_worksheet(name: title, escape_formulas: true) do |sheet|
      sheet.add_row(headers, types: Array.new(headers.size, :string))
      records.each do |record|
        values = yield(record)
        raise ArgumentError, "列数不一致" unless values.size == headers.size
        sheet.add_row(values, types: types)
      end
      sheet.column_widths(*widths) if widths
    end
    [ package.to_stream.string, records.size ]
  end
end
