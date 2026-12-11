// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CopperBeechFlashMinter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public name = "Mock";
    string public symbol = "MCK";
    uint256 public decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfer;
    bool public failTransferFrom;

    constructor(uint256 supply) {
        balanceOf[msg.sender] = supply;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }
}

contract BorrowerCaller {
    CopperBeechFlashMinter public desk;
    MockToken public token;

    constructor(address desk_, address token_) {
        desk = CopperBeechFlashMinter(desk_);
        token = MockToken(token_);
    }

    function takeLoan(uint256 amount) external {
        desk.flashLoan(amount, "");
    }

    function onFlashLoan(address, uint256 amount, uint256 fee, bytes calldata) external {
        token.approve(address(desk), amount + fee);
    }
}

contract CopperBeechFlashMinterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MockToken private token;
    CopperBeechFlashMinter private desk;

    event Deposited(address indexed account, uint256 amount);
    event FlashLoaned(address indexed account, uint256 amount, uint256 fee);

    function setUp() external {
        token = new MockToken(1_000_000 ether);
        desk = new CopperBeechFlashMinter(address(token), 1000 ether, 100);
        token.approve(address(desk), type(uint256).max);
    }

    function testConfigurationGetters() external {
        require(desk.token() == address(token), "token");
        require(desk.perAccountCap() == 1000 ether, "cap");
        require(desk.feeBps() == 100, "fee");
        require(desk.available() == 0, "empty");
    }

    function testDepositPullsTokensAndEmits() external {
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(address(this), 500 ether);
        desk.deposit(500 ether);
        require(desk.available() == 500 ether, "available");
        require(token.balanceOf(address(this)) == 999_500 ether, "sender");
    }

    function testDepositsFromMultipleAccountsAccumulate() external {
        desk.deposit(200 ether);
        address other = address(0xBEEF);
        token.transfer(other, 300 ether);
        vm.prank(other);
        token.approve(address(desk), type(uint256).max);
        vm.prank(other);
        desk.deposit(300 ether);
        require(desk.available() == 500 ether, "combined");
    }

    function testDepositZeroReverts() external {
        try desk.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(desk.available() == 0, "unchanged");
    }

    function testDepositFailedPullReverts() external {
        token.setFailTransferFrom(true);
        try desk.deposit(100 ether) { revert("expected TransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        }
        require(desk.available() == 0, "unchanged");
    }

    function testFlashLoanHappyPathEmitsAndCollectsFee() external {
        desk.deposit(500 ether);
        BorrowerCaller borrower = new BorrowerCaller(address(desk), address(token));
        token.transfer(address(borrower), 5 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit FlashLoaned(address(borrower), 100 ether, 1 ether);
        borrower.takeLoan(100 ether);
        require(desk.available() == 501 ether, "pool gains fee");
        require(token.balanceOf(address(borrower)) == 4 ether, "borrower pays fee");
    }

    function testFlashLoanAboveCapReverts() external {
        desk.deposit(500 ether);
        BorrowerCaller borrower = new BorrowerCaller(address(desk), address(token));
        try borrower.takeLoan(1001 ether) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 1001 ether, 1000 ether)),
                "wrong revert data"
            );
        }
        require(desk.available() == 500 ether, "unchanged");
    }

    function testFlashLoanZeroReverts() external {
        desk.deposit(500 ether);
        BorrowerCaller borrower = new BorrowerCaller(address(desk), address(token));
        try borrower.takeLoan(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(desk.available() == 500 ether, "unchanged");
    }
}
