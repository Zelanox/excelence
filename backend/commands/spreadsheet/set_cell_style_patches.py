from backend.commands.command import Command


class SetCellStylePatchesCommand(Command):
    def __init__(self, document, patches):
        self.document = document
        self.patches = patches

    def execute(self):
        return self.document.set_cell_style_patches(self.patches)
