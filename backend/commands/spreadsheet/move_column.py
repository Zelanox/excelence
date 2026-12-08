from backend.commands.command import Command


class MoveColumnCommand(Command):
    def __init__(self, document, name, before):
        self.document = document
        self.name = name
        self.before = before

    def execute(self):
        return self.document.move_column(self.name, self.before)
