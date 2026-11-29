import copy
import os
import tempfile
import shutil
from datetime import date, datetime, time

import pandas as pd

from openpyxl import Workbook
from openpyxl import load_workbook
from openpyxl.utils.dataframe import dataframe_to_rows
from openpyxl.utils.datetime import to_excel

from backend.utils.logger import get_logger

logger = get_logger("excel_storage")

# ==========================================================
# Initialization
# ==========================================================

class ExcelStorage:

    def __init__(
        self,
        read_only=False,
        keep_vba=False,
        data_only=False,
    ):

        self.read_only = read_only
        self.keep_vba = keep_vba
        self.data_only = data_only

    # ==========================================================
    # Workbook
    # ==========================================================

    def open(self, filename):

        if not self.exists(filename):
            return None

        if not self.is_excel_file(filename):
            return None

        return load_workbook(
            filename,
            read_only=self.read_only,
            keep_vba=self.keep_vba,
            data_only=self.data_only
        )


    def create(self):

        return Workbook()


    def save(self, workbook, filename):

        if workbook is None:
            return False

        folder = os.path.dirname(filename)

        if folder:
            os.makedirs(folder, exist_ok=True)

        # dir=folder keeps the temp file on the same filesystem/drive as
        # the destination - os.replace() below requires that on Windows
        # (it raises WinError 17 "cannot move to a different disk
        # drive" otherwise, e.g. when Python's default temp dir is on
        # C: but the documents folder is on a different drive like E:).
        # The system temp dir was silently unsafe here.
        fd, temp = tempfile.mkstemp(suffix=".xlsx", dir=folder or None)
        os.close(fd)

        try:

            workbook.save(temp)

            os.replace(
                temp,
                filename
            )

        finally:

            if os.path.exists(temp):

                try:
                    os.remove(temp)
                except Exception:
                    pass

        return True

    def write_bytes(self, data, filename):
        """
        Write raw file bytes directly to disk, atomically (write to a
        temp file, then replace) - the same safety pattern as save(),
        but for an already-complete file (e.g. an uploaded .xlsx) rather
        than an in-memory Workbook that needs openpyxl to serialize it.
        Deliberately doesn't round-trip the bytes through openpyxl, so
        an uploaded workbook that Excel can open but openpyxl can't
        fully parse still gets stored correctly - only is_excel_file's
        extension check gates what's accepted, not a full parse.

        Args:
            data: Raw file content.
            filename: Absolute destination path.

        Returns:
            True if the file was written successfully, otherwise False.
        """

        folder = os.path.dirname(filename)

        if folder:
            os.makedirs(folder, exist_ok=True)

        # dir=folder - see the comment in save() above; same-filesystem
        # requirement for os.replace() applies here too.
        fd, temp = tempfile.mkstemp(suffix=".xlsx", dir=folder or None)

        try:

            with os.fdopen(fd, "wb") as handle:
                handle.write(data)

            os.replace(
                temp,
                filename
            )

        except Exception:

            logger.exception("Failed writing uploaded bytes to %s", filename)
            return False

        finally:

            if os.path.exists(temp):

                try:
                    os.remove(temp)
                except Exception:
                    pass

        return True

    # ==========================================================
    # Worksheet <-> DataFrame
    # ==========================================================

    def read_sheet(self, sheet):
        rows = []

        for row in sheet.iter_rows():
            values = []

            for cell in row:
                value = cell.value

                # Excel dates are numeric serials with a date number format.
                # Keep the serial in the document model so formulas and
                # display formatting operate on the original numeric value.
                if cell.is_date and isinstance(value, (date, datetime, time)):
                    value = to_excel(value, sheet.parent.epoch)

                values.append(value)

            rows.append(values)

        if not rows:
            return pd.DataFrame()

        dataframe = pd.DataFrame(
            rows[1:],
            columns=rows[0]
        )

        return self._normalize_dataframe(dataframe)


    def write_sheet(self, sheet, dataframe):

        self._clear_sheet(sheet)

        for row in dataframe_to_rows(
            dataframe,
            index=False,
            header=True
        ):
            sheet.append(row)

        return sheet


    # ==========================================================
    # Private Helpers
    # ==========================================================

    def _normalize_dataframe(self, dataframe):

        dataframe = dataframe.copy()

        dataframe.columns = [
            str(column)
            for column in dataframe.columns
        ]

        return dataframe


    def _clear_sheet(self, sheet):

        if sheet.max_row:
            sheet.delete_rows(
                1,
                sheet.max_row
            )

    # ==========================================================
    # Extract Styles
    # ==========================================================

    def _extract_styles(self, worksheet):

        styles = {

            "column_dimensions": (
                self._extract_column_dimensions(
                    worksheet
                )
            ),

            "row_dimensions": (
                self._extract_row_dimensions(
                    worksheet
                )
            ),

            "cell_styles": (
                self._extract_cell_styles(
                    worksheet
                )
            )

        }

        return styles

    # ==========================================================
    # Extract Column Dimensions
    # ==========================================================

    def _extract_column_dimensions(self, worksheet):

        dimensions = {}

        for column, dimension in (
            worksheet.column_dimensions.items()
        ):

            dimensions[column] = {

                "width": dimension.width,

                "hidden": dimension.hidden

            }

        return dimensions

    # ==========================================================
    # Extract Row Dimensions
    # ==========================================================

    def _extract_row_dimensions(self, worksheet):

        dimensions = {}

        for row, dimension in (
            worksheet.row_dimensions.items()
        ):

            dimensions[row] = {

                "height": dimension.height,

                "hidden": dimension.hidden

            }

        return dimensions

    # ==========================================================
    # Extract Cell Styles
    # ==========================================================

    def _extract_cell_styles(self, worksheet):

        styles = {}

        for row in worksheet.iter_rows():

            for cell in row:

                if cell.has_style:

                    styles[cell.coordinate] = {

                        "font": copy.copy(cell.font),

                        "fill": copy.copy(cell.fill),

                        "border": copy.copy(cell.border),

                        "alignment": copy.copy(cell.alignment),

                        "number_format": cell.number_format,

                        "protection": copy.copy(cell.protection)

                    }

        return styles

    # ==========================================================
    # Restore Styles
    # ==========================================================

    def _restore_styles(self, worksheet, styles):

        if not styles:
            return

        self._restore_column_dimensions(

            worksheet,

            styles.get(
                "column_dimensions",
                {}
            )

        )

        self._restore_row_dimensions(

            worksheet,

            styles.get(
                "row_dimensions",
                {}
            )

        )

        self._restore_cell_styles(

            worksheet,

            styles.get(
                "cell_styles",
                {}
            )

        )

    # ==========================================================
    # Restore Column Dimensions
    # ==========================================================

    def _restore_column_dimensions(
        self,
        worksheet,
        dimensions
    ):

        for column, data in dimensions.items():

            dimension = worksheet.column_dimensions[column]

            dimension.width = data.get("width")

            dimension.hidden = data.get(
                "hidden",
                False
            )

    # ==========================================================
    # Restore Row Dimensions
    # ==========================================================

    def _restore_row_dimensions(
        self,
        worksheet,
        dimensions
    ):

        for row, data in dimensions.items():

            dimension = worksheet.row_dimensions[row]

            dimension.height = data.get("height")

            dimension.hidden = data.get(
                "hidden",
                False
            )

    # ==========================================================
    # Restore Cell Styles
    # ==========================================================

    def _restore_cell_styles(
        self,
        worksheet,
        styles
    ):

        for coordinate, style in styles.items():

            cell = worksheet[coordinate]

            cell.font = copy.copy(
                style["font"]
            )

            cell.fill = copy.copy(
                style["fill"]
            )

            cell.border = copy.copy(
                style["border"]
            )

            cell.alignment = copy.copy(
                style["alignment"]
            )

            cell.number_format = (
                style["number_format"]
            )

            cell.protection = copy.copy(
                style["protection"]
            )


    # ==========================================================
    # File Operations
    # ==========================================================

    def exists(self, filename):

        return os.path.isfile(filename)

    
    def is_excel_file(self, filename):

        extension = os.path.splitext(filename)[1].lower()

        return extension in (
            ".xlsx",
            ".xlsm",
            ".xltx",
            ".xltm",
        )

    
    def list_documents(self, folder):

        if not os.path.isdir(folder):
            return []

        documents = []

        for filename in os.listdir(folder):

            path = os.path.join(
                folder,
                filename
            )

            if (
                os.path.isfile(path)
                and self.is_excel_file(filename)
            ):
                documents.append(filename)

        documents.sort()

        return documents

    
    def delete(self, filename):

        if not self.exists(filename):
            return False

        try:

            os.remove(filename)

            return True

        except Exception:

            return False

    
    def copy(self, source, destination):

        if not self.exists(source):
            return False

        folder = os.path.dirname(destination)

        if folder:
            os.makedirs(folder, exist_ok=True)

        try:

            shutil.copy2(
                source,
                destination
            )

            return True

        except Exception:

            return False


    def rename(self, old_name, new_name):

        if not self.exists(old_name):
            return False

        try:

            os.rename(
                old_name,
                new_name
            )

            return True

        except Exception:

            return False


    def create_folder(self, folder):

        os.makedirs(
            folder,
            exist_ok=True
        )

        return True