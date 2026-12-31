// SPDX-License-Identifier: MIT
pragma solidity 0.8.20; //Do not change the solidity version as it negatively impacts submission grading

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract DEX {
    /////////////////
    /// Errors //////
    /////////////////

    error DexAlreadyInitialized();
    error TokenTransferFailed();
    error InvalidEthAmount();
    error InvalidTokenAmount();
    error InsufficientTokenBalance(uint256 available, uint256 required);
    error InsufficientTokenAllowance(uint256 available, uint256 required);
    error EthTransferFailed(address to, uint256 amount);
    error InsufficientLiquidity(uint256 available, uint256 required);



    //////////////////////
    /// State Variables //
    //////////////////////

    IERC20 public immutable token;
    uint256 public totalLiquidity;
    mapping(address => uint256) public liquidity;

    ////////////////
    /// Events /////
    ////////////////

    event EthToTokenSwap(address swapper, uint256 tokenOutput, uint256 ethInput); // token comes first by convention
    event TokenToEthSwap(address swapper, uint256 tokensInput, uint256 ethOutput); // token comes first by convention
    event LiquidityProvided(address liquidityProvider, uint256 liquidityMinted, uint256 ethInput, uint256 tokensInput);
    event LiquidityRemoved(address liquidityRemover, uint256 liquidityWithdrawn, uint256 tokensOutput, uint256 ethOutput);

    ///////////////////
    /// Constructor ///
    ///////////////////

    constructor(address tokenAddr) {
        token = IERC20(tokenAddr);
    }

    ///////////////////
    /// Functions /////
    ///////////////////

    function init(uint256 tokens) public payable returns (uint256 initialLiquidity) {
        if (totalLiquidity != 0) {
            revert DexAlreadyInitialized();
        }
        totalLiquidity = address(this).balance;
        
        liquidity[msg.sender] = totalLiquidity;
        bool success = token.transferFrom(msg.sender, address(this), tokens);
        if (!success) {
            revert TokenTransferFailed();
        }
        return totalLiquidity;
    }

    function price(uint256 xInput, uint256 xReserves, uint256 yReserves) public pure returns (uint256 yOutput) {
        return xInput * 997 * yReserves / (1000 * xReserves + xInput * 997);        
    }
    /*
    (xReserve + xInputWithFee)(yReserve - yOutput) = k = xReserve * yReserve
    <=> (xReserve + xInputWithFee) * (yOutput) = xInputWithFee * yReserve 
    <=> yOutput = xInputWithFee * yReserve / (xReserve + xInputWithFee)

    xInputWithFee = xInput * 997 / 1000
    => yOutput = xInput * 997 * yReserve / (1000 * xReserve + xInput * 997)
    */

    function getLiquidity(address lp) public view returns (uint256 lpLiquidity) {
        return liquidity[lp];
    }

    function ethToToken() public payable returns (uint256 tokenOutput) {
        if (msg.value == 0) {
            revert InvalidEthAmount();
        }
        uint256 ethReserve = address(this).balance - msg.value;
        uint256 tokenBalance = token.balanceOf(address(this));
        tokenOutput = price(msg.value, ethReserve, tokenBalance);
        bool success = token.transfer(msg.sender, tokenOutput); // if no
        if (!success) {
            revert TokenTransferFailed();
        }
        emit EthToTokenSwap(msg.sender, tokenOutput, msg.value);
        return tokenOutput;
    }

    function tokenToEth(uint256 tokenInput) public returns (uint256 ethOutput) {
        if (tokenInput == 0) {
            revert InvalidTokenAmount();
        }
        uint256 userTokenBalance = token.balanceOf(msg.sender);
        if (tokenInput > userTokenBalance) {
            revert InsufficientTokenBalance(userTokenBalance, tokenInput);
        }
        uint256 allow = token.allowance(msg.sender, address(this));
        if (tokenInput > allow) revert InsufficientTokenAllowance(allow, tokenInput);

        uint256 ethReserve = address(this).balance;
        uint256 tokenReserve = token.balanceOf(address(this));
        ethOutput = price(tokenInput, tokenReserve, ethReserve);

        bool success = token.transferFrom(msg.sender, address(this), tokenInput);
        if (!success) {
            revert TokenTransferFailed();
        }
        (bool sent, ) = msg.sender.call{value: ethOutput}(""); // get token to our contract first, then transfer fee later. can we attack this using the receive() function from the user contract.
        if (!sent) revert EthTransferFailed(msg.sender, ethOutput);
        emit TokenToEthSwap(msg.sender, tokenInput, ethOutput);
        return ethOutput;
    }

    /*
        xReserveAfter/yReserveAfter = xReservePrev/yReservePrev = (xReserveAfter - xReservePrev)/(yReserveAfter - yReservePrev) = msg.value / tokensDeposited
    */
    function deposit() public payable returns (uint256 tokensDeposited) {
        if (msg.value == 0) {
            revert InvalidEthAmount();
        }
        uint256 ethReserve = (address(this).balance - msg.value);
        tokensDeposited = msg.value * token.balanceOf(address(this)) / ethReserve + 1; // use prev, +1 to favor the DEX contract
        uint256 userTokenBalance = token.balanceOf(msg.sender);
        if (tokensDeposited > userTokenBalance) {
            revert InsufficientTokenBalance(userTokenBalance, tokensDeposited);
        }
        uint256 allow = token.allowance(msg.sender, address(this));
        if (tokensDeposited > allow) {
            revert InsufficientTokenAllowance(allow, tokensDeposited);
        }
        bool transfered = token.transferFrom(msg.sender, address(this), tokensDeposited); // transfer first, and then update the values
        if (!transfered) {
            revert TokenTransferFailed();
        }
        uint256 liquidityMinted = msg.value * totalLiquidity / ethReserve; 
        liquidity[msg.sender] += liquidityMinted; // keeping the money/share ratio the same, so not affecting the old share keepers.
        totalLiquidity += liquidityMinted;
        emit LiquidityProvided(msg.sender, liquidityMinted, msg.value, tokensDeposited);
        return tokensDeposited;
    }

    function withdraw(uint256 amount) public returns (uint256 ethAmount, uint256 tokenAmount) {
        // amount is the shares which they want to get out
        if (amount > liquidity[msg.sender]) {
            revert InsufficientLiquidity(liquidity[msg.sender], amount);
        }
        // calculate these from the amount, it's the same chain of equals from above
        uint256 ethReserve = address(this).balance;
        uint256 tokenReserve = token.balanceOf(address(this));
        ethAmount = amount * ethReserve / totalLiquidity;
        tokenAmount = amount * tokenReserve / totalLiquidity;

        liquidity[msg.sender] -= amount; // subtract before calling its external receive function
        totalLiquidity -= amount;

        bool transfered = token.transfer(msg.sender, tokenAmount);
        if (!transfered) {
            revert TokenTransferFailed();
        }
        (bool sent, ) = msg.sender.call{value: ethAmount}("");
        if (!sent) {
            revert EthTransferFailed(msg.sender, ethAmount);
        }

        emit LiquidityRemoved(msg.sender, amount, tokenAmount, ethAmount);
        return (ethAmount, tokenAmount);
    }
}
