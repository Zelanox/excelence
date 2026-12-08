from dataclasses import dataclass, field

from backend.models.cell_style import CellStylePatch
from backend.models.sheet import Sheet
from backend.models.spreadsheet_status import SpreadsheetData


@dataclass(slots=True)
class Spreadsheet:

    sheets: list[Sheet] = field(default_factory=list)

    active_sheet: int = 0

    def current_sheet(self):

        if not self.sheets:
            return None

        return self.sheets[self.active_sheet]

    def current_sheet_name(self):

        sheet = self.current_sheet()

        if sheet is None:
            return ""

        return sheet.name

    def sheet_names(self):

        return [

            sheet.name

            for sheet in self.sheets

        ]


    def sheet_ids(self):

        return [

            sheet.sheet_id

            for sheet in self.sheets

        ]


    def current_sheet_id(self):

        sheet = self.current_sheet()

        if sheet is None:
            return ""

        return sheet.sheet_id


    def get_sheet(self, name):

        for sheet in self.sheets:

            if sheet.name == name:

                return sheet

        return None

    def set_active_sheet(self, name):

        for index, sheet in enumerate(self.sheets):

            if sheet.name == name:

                self.active_sheet = index

                return True

        return False

    def row_count(self):

        sheet = self.current_sheet()

        if sheet is None:
            return 0

        return sheet.row_count

    def column_count(self):

        sheet = self.current_sheet()

        if sheet is None:
            return 0

        return sheet.column_count

    def filtered_row_count(self):

        sheet = self.current_sheet()

        if sheet is None:
            return 0

        return sheet.filtered_row_count()

    def headers(self):

        sheet = self.current_sheet()

        if sheet is None:
            return []

        return sheet.headers

    def data(self):

        sheet = self.current_sheet()

        if sheet is None:
            return SpreadsheetData()

        return sheet.data()

    def search(self, text):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.search(text)

    def clear_search(self):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.clear_search()

    def sort(self, rules, reapply=False):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.sort(rules, reapply=reapply)

    def clear_sort(self):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.clear_sort()

    def edit_cell(
        self,
        row,
        column,
        value
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.edit_cell(
            row,
            column,
            value
        )

    def edit_cells(self, edits):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.edit_cells(edits)

    def append_row(self, first_value=None):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.append_row(first_value)

    def insert_row(self, index=None):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.insert_row(index)

    def delete_row(self, index):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.delete_row(index)

    def insert_column(
        self,
        name,
        index=None
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.insert_column(
            name,
            index
        )

    def delete_column(
        self,
        name
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.delete_column(name)

    def rename_column(
        self,
        old_name,
        new_name
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.rename_column(old_name, new_name)

    def move_column(self, name, before):
        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.move_column(name, before)

    def set_column_width(
        self,
        name,
        width
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.set_column_width(name, width)

    def set_rtl(
        self,
        rtl
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.set_rtl(rtl)

    def set_cell_style(
        self,
        start_row,
        start_column,
        end_row,
        end_column,
        values=None,
        reset=None
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.set_cell_style(
            start_row,
            start_column,
            end_row,
            end_column,
            values,
            reset
        )

    def set_cell_style_ranges(
        self,
        ranges,
        values=None,
        reset=None
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.set_cell_style_ranges(ranges, values, reset)

    def set_cell_style_patches(self, patches: list[CellStylePatch]) -> bool:
        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.set_cell_style_patches(patches)

    def set_appearance(
        self,
        values=None,
        reset=None
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.set_appearance(values, reset)

    def set_text_defaults(
        self,
        values=None,
        reset=None
    ):

        sheet = self.current_sheet()

        if sheet is None:
            return False

        return sheet.set_text_defaults(values, reset)