// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuartzConstantPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public constant name = "Mock";
    string public constant symbol = "MCK";
    uint8 public constant decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract QuartzConstantPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LiquidityAdded(address indexed account, uint256 ethAmount, uint256 tokenAmount);
    event EthToTokenSwap(address indexed sender, address indexed recipient, uint256 ethIn, uint256 tokensOut);
    event TokenToEthSwap(address indexed sender, address indexed recipient, uint256 tokensIn, uint256 ethOut);

    receive() external payable {}

    function _seed(uint256 ethAmount, uint256 tokenAmount) private returns (QuartzConstantPool pool, MockToken tok) {
        tok = new MockToken();
        pool = new QuartzConstantPool(address(tok));
        tok.mint(address(this), tokenAmount);
        tok.approve(address(pool), type(uint256).max);
        vm.deal(address(this), ethAmount + 1 ether);
        pool.addLiquidity{value: ethAmount}(tokenAmount);
    }

    function _quote(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) private pure returns (uint256) {
        return (reserveOut * amountIn * 997) / (reserveIn * 1000 + amountIn * 997);
    }

    function testAddLiquidityUpdatesReservesAndEmits() external {
        MockToken tok = new MockToken();
        QuartzConstantPool pool = new QuartzConstantPool(address(tok));
        tok.mint(address(this), 20_000 ether);
        tok.approve(address(pool), type(uint256).max);
        vm.deal(address(this), 11 ether);
        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityAdded(address(this), 10 ether, 20_000 ether);
        (uint256 ethAdded, uint256 tokensAdded) = pool.addLiquidity{value: 10 ether}(20_000 ether);
        require(ethAdded == 10 ether && tokensAdded == 20_000 ether);
        (uint256 ethReserve, uint256 tokenReserve) = pool.getReserves();
        require(ethReserve == 10 ether && tokenReserve == 20_000 ether);
        require(pool.contributedOf(address(this)) == 10 ether);
        require(pool.maxContribution() == 10 ether);
        require(pool.token() == address(tok));
        require(tok.balanceOf(address(pool)) == 20_000 ether);
    }

    function testContributionCapEnforcedPerAccount() external {
        MockToken tok = new MockToken();
        QuartzConstantPool pool = new QuartzConstantPool(address(tok));
        tok.mint(address(this), 1_000_000 ether);
        tok.approve(address(pool), type(uint256).max);
        vm.deal(address(this), 20 ether);
        pool.addLiquidity{value: 6 ether}(1_000 ether);
        try pool.addLiquidity{value: 5 ether}(1_000 ether) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 11 ether, 10 ether)));
        }
        require(pool.contributedOf(address(this)) == 6 ether);
        (uint256 ethReserve, ) = pool.getReserves();
        require(ethReserve == 6 ether);
    }

    function testContributionExactlyAtCapSucceeds() external {
        MockToken tok = new MockToken();
        QuartzConstantPool pool = new QuartzConstantPool(address(tok));
        tok.mint(address(this), 1_000 ether);
        tok.approve(address(pool), type(uint256).max);
        vm.deal(address(this), 10 ether);
        pool.addLiquidity{value: 10 ether}(1_000 ether);
        require(pool.contributedOf(address(this)) == 10 ether);
    }

    function testAddLiquidityZeroValuesRevert() external {
        MockToken tok = new MockToken();
        QuartzConstantPool pool = new QuartzConstantPool(address(tok));
        tok.mint(address(this), 1_000 ether);
        tok.approve(address(pool), type(uint256).max);
        vm.deal(address(this), 2 ether);
        try pool.addLiquidity{value: 0}(1_000 ether) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try pool.addLiquidity{value: 1 ether}(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        (uint256 ethReserve, uint256 tokenReserve) = pool.getReserves();
        require(ethReserve == 0 && tokenReserve == 0);
    }

    function testSwapEthForTokenHappyPath() external {
        (QuartzConstantPool pool, MockToken tok) = _seed(10 ether, 20_000 ether);
        uint256 ethIn = 1 ether;
        uint256 expectedOut = _quote(ethIn, 10 ether, 20_000 ether);
        vm.expectEmit(true, true, false, true, address(pool));
        emit EthToTokenSwap(address(this), address(this), ethIn, expectedOut);
        uint256 out = pool.swapEthForToken{value: ethIn}(expectedOut, address(this));
        require(out == expectedOut);
        require(tok.balanceOf(address(this)) == out);
        (uint256 ethReserve, uint256 tokenReserve) = pool.getReserves();
        require(ethReserve == 11 ether && tokenReserve == 20_000 ether - out);
    }

    function testSwapEthForTokenSlippageReverts() external {
        (QuartzConstantPool pool, ) = _seed(10 ether, 20_000 ether);
        uint256 ethIn = 1 ether;
        uint256 expectedOut = _quote(ethIn, 10 ether, 20_000 ether);
        vm.deal(address(this), 1 ether);
        try pool.swapEthForToken{value: ethIn}(expectedOut + 1, address(this)) { revert("expected SlippageExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SlippageExceeded.selector, expectedOut, expectedOut + 1)));
        }
        (uint256 ethReserve, ) = pool.getReserves();
        require(ethReserve == 10 ether);
    }

    function testSwapTokenForEthHappyPath() external {
        (QuartzConstantPool pool, MockToken tok) = _seed(10 ether, 20_000 ether);
        tok.mint(address(this), 2_000 ether);
        tok.approve(address(pool), type(uint256).max);
        uint256 tokenIn = 1_000 ether;
        uint256 expectedOut = _quote(tokenIn, 20_000 ether, 10 ether);
        uint256 ethBefore = address(this).balance;
        vm.expectEmit(true, true, false, true, address(pool));
        emit TokenToEthSwap(address(this), address(this), tokenIn, expectedOut);
        uint256 out = pool.swapTokenForEth(tokenIn, expectedOut, address(this));
        require(out == expectedOut);
        require(address(this).balance == ethBefore + out);
        (uint256 ethReserve, uint256 tokenReserve) = pool.getReserves();
        require(ethReserve == 10 ether - out && tokenReserve == 20_000 ether + tokenIn);
    }

    function testSwapOnEmptyPoolReverts() external {
        MockToken tok = new MockToken();
        QuartzConstantPool pool = new QuartzConstantPool(address(tok));
        vm.deal(address(this), 1 ether);
        try pool.swapEthForToken{value: 1 ether}(0, address(this)) { revert("expected InsufficientLiquidity"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientLiquidity.selector)));
        }
        tok.mint(address(this), 1_000 ether);
        tok.approve(address(pool), type(uint256).max);
        try pool.swapTokenForEth(1_000 ether, 0, address(this)) { revert("expected InsufficientLiquidity"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientLiquidity.selector)));
        }
    }

    function testSwapZeroAmountsRevert() external {
        (QuartzConstantPool pool, MockToken tok) = _seed(10 ether, 20_000 ether);
        vm.deal(address(this), 1 ether);
        try pool.swapEthForToken{value: 0}(0, address(this)) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        tok.mint(address(this), 1_000 ether);
        tok.approve(address(pool), type(uint256).max);
        try pool.swapTokenForEth(0, 0, address(this)) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testMultipleLiquidityProvidersTrackedSeparately() external {
        MockToken tok = new MockToken();
        QuartzConstantPool pool = new QuartzConstantPool(address(tok));
        address other = address(0xBEEF);
        tok.mint(address(this), 1_000 ether);
        tok.mint(other, 2_000 ether);
        tok.approve(address(pool), type(uint256).max);
        vm.deal(address(this), 5 ether);
        vm.deal(other, 8 ether);
        pool.addLiquidity{value: 5 ether}(1_000 ether);
        vm.prank(other);
        tok.approve(address(pool), type(uint256).max);
        vm.prank(other);
        pool.addLiquidity{value: 8 ether}(2_000 ether);
        require(pool.contributedOf(address(this)) == 5 ether);
        require(pool.contributedOf(other) == 8 ether);
        (uint256 ethReserve, uint256 tokenReserve) = pool.getReserves();
        require(ethReserve == 13 ether && tokenReserve == 3_000 ether);
    }
}
