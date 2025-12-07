// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./governance/IGovernanceToken.sol";
import "./tax/ITaxHandler.sol";
import "./trasury/ITreasuryHandler.sol";

contract Meme is IERC20, IGovernanceToken {
    // erc20状态变量
    string private _name;
    string private _symbol;
    uint256 private _totalSupply;
    mapping(address account => uint256) private _balances;
    mapping(address account => mapping(address spender => uint256))
        private _allowances;

    // 其它状态变量
    ITaxHandler public taxHandler;
    ITreasuryHandler public treasuryHandler;
    address public owner;
    mapping(address => address) delegates;
    mapping(address => uint32) numCheckpoints;
    mapping(address => mapping(uint32 => Checkpoint)) checkpoints;
    bytes32 public constant DOMAIN_TYPEHASH =
        keccak256(
            "EIP712Domain(string name,uint256 chainId,address verifyingContract)"
        );
    bytes32 public constant DELEGATION_TYPEHASH =
        keccak256("Delegation(address delegatee,uint256 nonce,uint256 expiry)");
    mapping(address => uint256) public nonces;

    // 事件
    event TaxHandlerChanged(address oldAddress, address newAddress);
    event TreasuryHandlerChanged(address oldAddress, address newAddress);
    event Transfer(address from, address to, uint256 amount);
    event Approval(address from, address to, uint256 amount);

    // 构造函数
    constructor(
        string memory name_,
        string memory symbol_,
        address taxHandler_,
        adddress treasuryHandler_
    ) {
        _name = name_;
        _symbol = symbol_;
        _balances[msg.sender] = totalSupply();

        taxHandler = ITaxHandler(taxHandler_);
        treasuryHandler = ITreasuryHandler(treasuryHandler_);

        owner = msg.sender;
    }

    // erc20基础查询函数

    function name() public view override returns (string memory) {
        return _name;
    }

    function symbol() public view override returns (string memory) {
        return _symbol;
    }

    // 默认10的13次方，10万亿
    function totalSupply() public view override returns (uint256) {
        return 1e13 * 1e9;
    }

    function decimals() public view override returns (uint8) {
        return 9;
    }

    function balanceOf(address account) public view override returns (uint256) {
        return _balances[account];
    }

    function allowance(
        address owner,
        address spender
    ) public view virtual returns (uint256) {
        return _allowances[owner][spender];
    }

    // erc20操作类函数

    function transfer(
        address to,
        uint256 value
    ) public override returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    function approve(
        address spender,
        uint256 value
    ) public override returns (bool) {
        _approve(msg.sender, spender, value);
        return true;
    }

    function transferFrom(
        address from,
        address to,
        uint256 value
    ) public override returns (bool) {
        // 先校验授权金额是否足够
        require(
            _allowances[from][msg.sender] >= value,
            "Allowance is no enough!"
        );

        _transfer(from, to, value);

        _approve(from, msg.sender, _allowances[from][msg.sender] - value);
        return true;
    }

    function increaseAllowance(
        address spender,
        uint256 value
    ) external returns (bool) {
        _approve(msg.sender, spender, _allowances[msg.sender][spender] + value);
    }

    function decreaseAllowance(
        address spender,
        uint256 value
    ) external returns (bool) {
        require(
            _allowances[msg.sender][spender] >= value,
            "Allowance is no enough!"
        );
        unchecked {
            _approve(
                msg.sender,
                spender,
                _allowances[msg.sender][spender] - value
            );
        }
    }

    // 内部函数

    function _transfer(address from, address to, uint256 amount) internal {
        require(from != address(0), "From is not zero address!");
        require(to != address(0), "To is not zero address!");
        require(amount > 0, "Amount is greate than 0!");
        require(
            _balances[from] >= amount,
            "Amount is less than from`s balances"
        );

        // 国库预处理
        treasuryHandler.beforeTransferHandler(from, to, amount);

        // 获取交易税
        uint256 tax = taxHandler.getTax(from, to, amount);

        _balances[from] -= amount;
        _balances[to] += (amount - tax);

        // 投票权转移
        _moveDelegates(delegates[from], delegates[to], uint224(amount - tax));

        // 处理交易税
        if (tax > 0) {
            _balances[address(treasuryHandler)] += tax;

            // 投票权转移
            _moveDelegates(
                delegates[from],
                delegates[address(treasuryHandler)],
                uint224(tax)
            );

            // 记录日志
            emit Transfer(from, address(treasuryHandler), tax);
        }

        // 国库后处理
        treasuryHandler.afterTransferHandler(from, to, amount);
        emit Transfer(from, to, amount - tax);
    }

    function _approve(address from, address to, uint256 amount) internal {
        require(from != address(0), "From is not zero address!");
        require(to != address(0), "To is not zero address!");

        _allowances[from][to] = amount;

        emit Approval(from, to, amount);
    }

    function delegate(address delegatee) external returns (bool) {
        _delegate(msg.sender, delegatee);
        return true;
    }

    function delegateBySig(
        address delegatee,
        uint256 nonce,
        uint256 expiry,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        bytes32 domainSeparator = keccak256(
            abi.encode(
                DOMAIN_TYPEHASH,
                keccak256(bytes(name())),
                block.chainid,
                address(this)
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(DELEGATION_TYPEHASH, delegatee, nonce, expiry)
        );
        bytes32 digest = keccak256(
            abi.encodePacked("\x19\x01", domainSeparator, structHash)
        );
        address signatory = ecrecover(digest, v, r, s);

        require(
            signatory != address(0),
            "FLOKI:delegateBySig:INVALID_SIGNATURE: Received signature was invalid."
        );
        require(
            block.timestamp <= expiry,
            "FLOKI:delegateBySig:EXPIRED_SIGNATURE: Received signature has expired."
        );
        require(
            nonce == nonces[signatory]++,
            "FLOKI:delegateBySig:INVALID_NONCE: Received nonce was invalid."
        );

        return _delegate(signatory, delegatee);
    }

    function getVotesAtBlock(
        address account,
        uint32 blockNumber
    ) public view returns (uint224) {
        uint32 num = numCheckpoints[account];

        if (num == 0) {
            return 0;
        }

        if (checkpoints[account][num - 1].blockNumber <= blockNumber) {
            return checkpoints[account][num - 1].votes;
        }

        // 二分法查找
        uint32 lower = 0;
        uint32 upper = num - 1;
        while (lower < upper) {
            uint32 center = lower + (upper - lower) / 2;

            if (checkpoints[account][center].blocknumber == blockNumber) {
                return checkpoints[account][center].votes;
            } else if (checkpoints[account][center].blocknumber > blockNumber) {
                upper = center;
            } else {
                lower = center;
            }
        }
        return checkpoints[account][lower].votes;
    }

    // 记录税务handler更新事件
    function setTaxHandler(address newAddress) external onlyOwner {
        address oldAddress = address(taxHandler);
        taxHandler = ITaxHandler(newAddress);
        emit TaxHandlerChanged(oldAddress, newAddress);
    }

    // 记录国库handler更新事件
    function setTreasuryHandler() external onlyOwner {
        address oldAddress = address(treasuryHandler);
        treasuryHandler = ITreasuryHandler(newAddress);
        emit TreasuryHandlerChanged(oldAddress, newAddress);
    }

    function _delegate(address delegator, address delegatee) private {
        address currentDelegatee = delegates[delegator];
        uint256 amount = _balances[delegator];
        delegates[delegator] = delegatee;

        emit DelegateChanged(delegator, currentDelegatee, delegatee);

        _moveDelegates(currentDelegate, delegatee, uint224(amount));
    }

    // 转移代理权
    function _moveDelegates(address from, address to, uint224 value) private {
        if (from == to) {
            return;
        }

        if (value == 0) {
            return;
        }

        if (from != address(0)) {
            // 转移次数
            uint32 num = numCheckpoints[from];
            // 上一次获得的票数
            uint224 oldVotes = num > 0 ? checkpoints[from][num - 1].votes : 0;
            // 最新票数
            uint224 newVotes = oldVotes - value;

            // 处理投票节点
            _writeCheckpoint(from, num, oldVotes, newVotes);
        }

        if (to != address(0)) {
            // 转移次数
            uint32 num = numCheckpoints[to];
            // 上一次获得的票数
            uint224 oldVotes = num > 0 ? checkpoints[to][num - 1].votes : 0;
            // 最新票数
            uint224 newVotes = oldVotes + value;

            // 处理投票节点
            _writeCheckpoint(from, num, oldVotes, newVotes);
        }
    }

    // 处理投票节点
    function _writeCheckpoint(
        address delegatee,
        uint32 numPoints,
        uint224 oldVotes,
        uint224 newVotes
    ) private {
        uint32 blockNumber = uint32(block.number);

        if (numPoints > 0) {
            if (
                checkpoints[delegatee][numPoints - 1].blocknumber < blockNumber
            ) {
                numCheckpoints[delegatee] += 1;
                checkpoints[delegatee][numPoints] = Checkpoint(
                    blockNumber,
                    newVotes
                );
            } else {
                checkpoints[delegatee][numPoints - 1].votes = newVotes;
            }
        } else {
            numCheckpoints[delegatee] += 1;
            checkpoints[delegatee][numPoints] = Checkpoint(
                blockNumber,
                newVotes
            );
        }

        emit DelegateVotesChanged(delegatee, oldVotes, newVotes);
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "The sender is not owner!");
        _;
    }
}
