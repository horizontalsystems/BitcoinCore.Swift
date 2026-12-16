open class BlockValidatorHelper: IBlockValidatorHelper {
    let storage: IStorage

    public init(storage: IStorage) {
        self.storage = storage
    }

    public func previous(for block: Block, count: Int) throws -> Block? {
        let previousHeight = block.height - count
        guard let previousBlock = try storage.blockByHeightStalePrioritized(height: previousHeight) else {
            return nil
        }
        return previousBlock
    }

    public func previousWindow(for block: Block, count: Int) throws -> [Block]? {
        let firstIndex = block.height - count
        let blocks = try storage.blocks(from: firstIndex, to: block.height - 1, ascending: true)
        guard blocks.count == count else {
            return nil
        }
        return blocks
    }
}
