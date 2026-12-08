from typing import Any, TYPE_CHECKING

from backend.commands.command import Command
from backend.commands.manager import CommandManager

from backend.commands.spreadsheet.edit_cell import EditCellCommand
from backend.commands.spreadsheet.insert_row import InsertRowCommand
from backend.commands.spreadsheet.delete_row import DeleteRowCommand
from backend.commands.spreadsheet.insert_column import InsertColumnCommand
from backend.commands.spreadsheet.delete_column import DeleteColumnCommand
from backend.commands.spreadsheet.rename_column import RenameColumnCommand
from backend.commands.spreadsheet.move_column import MoveColumnCommand
from backend.commands.spreadsheet.set_column_width import SetColumnWidthCommand
from backend.commands.spreadsheet.set_row_height import SetRowHeightCommand
from backend.commands.spreadsheet.set_rtl import SetRtlCommand
from backend.commands.spreadsheet.set_cell_style import SetCellStyleCommand
from backend.commands.spreadsheet.edit_cells import EditCellsCommand
from backend.commands.spreadsheet.append_row import AppendRowCommand
from backend.commands.spreadsheet.undo import UndoCommand
from backend.commands.spreadsheet.redo import RedoCommand
from backend.commands.spreadsheet.set_text_defaults import SetTextDefaultsCommand
from backend.commands.spreadsheet.set_appearance import SetAppearanceCommand
from backend.commands.spreadsheet.set_cell_style_ranges import SetCellStyleRangesCommand
from backend.models.cell_style import CellStylePatch
from backend.commands.spreadsheet.set_cell_style_patches import SetCellStylePatchesCommand
from backend.commands.spreadsheet.search import SearchCommand
from backend.commands.spreadsheet.clear_search import ClearSearchCommand
from backend.commands.spreadsheet.sort import SortCommand
from backend.commands.spreadsheet.clear_sort import ClearSortCommand
from backend.commands.spreadsheet.add_sheet import AddSheetCommand
from backend.commands.spreadsheet.rename_sheet import RenameSheetCommand
from backend.commands.spreadsheet.delete_sheet import DeleteSheetCommand

if TYPE_CHECKING:
    from backend.document.document import Document


class SpreadsheetService:
    """Coordinate spreadsheet write operations through commands and the document layer."""

    def __init__(self, document: "Document") -> None:
        self.document = document
        self.command_manager: CommandManager = CommandManager()

    def _execute(self, command: Command) -> bool:
        """Execute a command through the shared command manager."""
        return self.command_manager.execute(command)

    # ------------------------------------------------------
    # Editing
    # ------------------------------------------------------

    def edit_cell(self, row: int, column: int, value: Any) -> bool:
        command = EditCellCommand(
            self.document,
            row,
            column,
            value,
        )

        return self._execute(command)

    def edit_cells(self, edits: list[tuple[int, int, Any]]) -> bool:
        return self._execute(EditCellsCommand(self.document, edits))

    def append_row(self, first_value: str | None = None) -> bool:
        return self._execute(AppendRowCommand(self.document, first_value))

    def undo(self) -> bool:
        return self._execute(UndoCommand(self.document))

    def redo(self) -> bool:
        return self._execute(RedoCommand(self.document))

    def insert_row(self, index: int | None = None) -> bool:
        command = InsertRowCommand(
            self.document,
            index,
        )

        return self._execute(command)

    def delete_row(self, index: int) -> bool:
        command = DeleteRowCommand(
            self.document,
            index,
        )

        return self._execute(command)

    def insert_column(self, name: str, index: int | None = None) -> bool:
        command = InsertColumnCommand(
            self.document,
            name,
            index,
        )

        return self._execute(command)

    def delete_column(self, name: str) -> bool:
        command = DeleteColumnCommand(
            self.document,
            name,
        )

        return self._execute(command)

    def rename_column(self, old_name: str, new_name: str) -> bool:
        command = RenameColumnCommand(
            self.document,
            old_name,
            new_name,
        )

        return self._execute(command)

    def move_column(self, name: str, before: str | None) -> bool:
        return self._execute(MoveColumnCommand(self.document, name, before))

    def set_column_width(self, name: str, width: float) -> bool:
        command = SetColumnWidthCommand(
            self.document,
            name,
            width,
        )

        return self._execute(command)

    def set_row_height(self, row_id: str, height: float) -> bool:
        return self._execute(SetRowHeightCommand(self.document, row_id, height))

    def set_rtl(self, rtl: bool) -> bool:
        command = SetRtlCommand(
            self.document,
            rtl,
        )

        return self._execute(command)

    def set_cell_style(
        self,
        start_row: int,
        start_column: int,
        end_row: int,
        end_column: int,
        values: dict[str, Any] | None,
        reset: list[str] | None,
    ) -> bool:
        command = SetCellStyleCommand(
            self.document,
            start_row,
            start_column,
            end_row,
            end_column,
            values,
            reset,
        )

        return self._execute(command)

    def set_cell_style_ranges(
        self,
        ranges: list[tuple[int, int, int, int]],
        values: dict[str, Any] | None,
        reset: list[str] | None,
    ) -> bool:
        return self._execute(SetCellStyleRangesCommand(self.document, ranges, values, reset))

    def set_cell_style_patches(self, patches: list[CellStylePatch]) -> bool:
        return self._execute(
            SetCellStylePatchesCommand(self.document, patches)
        )

    def set_appearance(
        self,
        values: dict[str, Any] | None,
        reset: list[str] | None,
    ) -> bool:
        return self._execute(SetAppearanceCommand(self.document, values, reset))

    def set_text_defaults(
        self,
        values: dict[str, Any] | None,
        reset: list[str] | None,
    ) -> bool:
        command = SetTextDefaultsCommand(
            self.document,
            values,
            reset,
        )

        return self._execute(command)

    def search(self, text: str) -> bool:
        command = SearchCommand(
            self.document,
            text,
        )

        return self._execute(command)

    def clear_search(self) -> bool:
        command = ClearSearchCommand(
            self.document,
        )

        return self._execute(command)

    def sort(self, sort_rules: list[dict[str, Any]]) -> bool:
        command = SortCommand(
            self.document,
            sort_rules,
        )

        return self._execute(command)

    def clear_sort(self) -> bool:
        command = ClearSortCommand(
            self.document,
        )

        return self._execute(command)

    def add_sheet(self, name: str) -> bool:
        command = AddSheetCommand(
            self.document,
            name,
        )

        return self._execute(command)

    def rename_sheet(self, old_name: str, new_name: str) -> bool:
        command = RenameSheetCommand(
            self.document,
            old_name,
            new_name,
        )

        return self._execute(command)

    def delete_sheet(self, name: str) -> bool:
        command = DeleteSheetCommand(
            self.document,
            name,
        )

        return self._execute(command)